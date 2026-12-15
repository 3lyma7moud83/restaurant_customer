begin;

-- Serialize verification and consumption of the same actor's nonce.
CREATE OR REPLACE FUNCTION public.verify_and_consume_rpc_nonce(p_rpc_name text, p_action_scope text, p_request_id text, p_nonce text, p_request_signature text, p_payload jsonb DEFAULT '{}'::jsonb, p_raise_on_failure boolean DEFAULT true, p_actor_user_id uuid DEFAULT auth.uid(), p_metadata jsonb DEFAULT '{}'::jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
DECLARE
  v_rpc_name text := nullif(trim(p_rpc_name), '');
  v_action_scope text := coalesce(nullif(trim(p_action_scope), ''), 'default');
  v_request_id text := nullif(trim(p_request_id), '');
  v_nonce text := nullif(trim(p_nonce), '');
  v_signature text := nullif(trim(p_request_signature), '');
  v_payload_hash text := public.security_hash_text(coalesce(p_payload::text, '{}'));
  v_actor_user_id uuid;
  v_secret text;
  v_expected_signature text;
  v_now timestamptz := timezone('utc', now());
  v_reason text;
  v_row public.rpc_nonce_registry%rowtype;
  v_caller_role text := coalesce(auth.role(), '');
BEGIN
  IF v_caller_role = 'service_role' THEN
    v_actor_user_id := coalesce(p_actor_user_id, auth.uid());
  ELSE
    v_actor_user_id := auth.uid();
    IF v_actor_user_id IS NULL THEN
      IF p_raise_on_failure THEN
        RAISE EXCEPTION 'not_authenticated' USING errcode = '42501';
      END IF;
      RETURN false;
    END IF;
    IF p_actor_user_id IS NOT NULL AND p_actor_user_id IS DISTINCT FROM v_actor_user_id THEN
      RAISE EXCEPTION 'actor_mismatch' USING errcode = '42501';
    END IF;
  END IF;

  IF v_rpc_name IS NULL OR v_request_id IS NULL OR v_nonce IS NULL OR v_signature IS NULL THEN
    v_reason := 'missing_nonce_arguments';
    PERFORM public.register_replay_attempt(
      NULL, v_request_id, v_nonce, v_rpc_name, v_action_scope,
      v_actor_user_id, v_reason, v_payload_hash, v_signature, p_metadata
    );
    IF p_raise_on_failure THEN
      RAISE EXCEPTION 'rpc_replay_guard_violation:%', v_reason USING errcode = '42501';
    END IF;
    RETURN false;
  END IF;

  SELECT *
    INTO v_row
  FROM public.rpc_nonce_registry
  WHERE request_id = v_request_id
    AND actor_user_id IS NOT DISTINCT FROM v_actor_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    v_reason := 'nonce_not_found';
  ELSIF coalesce(v_row.nonce, '') <> v_nonce THEN
    v_reason := 'nonce_mismatch';
  ELSIF coalesce(v_row.rpc_name, '') <> v_rpc_name THEN
    v_reason := 'rpc_name_mismatch';
  ELSIF coalesce(v_row.action_scope, '') <> v_action_scope THEN
    v_reason := 'action_scope_mismatch';
  ELSIF v_row.actor_user_id IS DISTINCT FROM v_actor_user_id THEN
    v_reason := 'actor_mismatch';
  ELSIF v_row.status = 'consumed' THEN
    v_reason := 'already_consumed';
  ELSIF v_row.status = 'rejected' THEN
    v_reason := 'already_rejected';
  ELSIF v_row.status = 'expired' OR v_row.expires_at <= v_now THEN
    v_reason := 'expired_nonce';
  ELSIF coalesce(v_row.payload_hash, '') <> v_payload_hash THEN
    v_reason := 'payload_hash_mismatch';
  END IF;

  IF v_reason IS NULL THEN
    SELECT rpc_signature_secret
      INTO v_secret
    FROM public.security_runtime_config
    WHERE id = true
    LIMIT 1;

    IF coalesce(v_secret, '') = '' THEN
      v_secret := public.security_hash_text(v_actor_user_id::text);
    END IF;

    v_expected_signature := encode(
      extensions.hmac(
        concat_ws(
          '|', v_row.request_id, v_row.nonce, v_row.rpc_name, v_row.action_scope,
          v_row.actor_user_id::text, v_row.payload_hash,
          extract(epoch FROM v_row.expires_at)::bigint::text
        ),
        v_secret,
        'sha256'
      ),
      'hex'
    );

    IF v_expected_signature <> v_signature THEN
      v_reason := 'invalid_signature';
    END IF;
  END IF;

  IF v_reason IS NOT NULL THEN
    IF v_row.id IS NOT NULL THEN
      UPDATE public.rpc_nonce_registry
      SET status = CASE WHEN v_reason = 'expired_nonce' THEN 'expired' ELSE 'rejected' END,
          last_seen_at = v_now
      WHERE id = v_row.id
        AND status = 'prepared';
    END IF;

    PERFORM public.register_replay_attempt(
      v_row.id, v_request_id, v_nonce, v_rpc_name, v_action_scope,
      v_actor_user_id, v_reason, v_payload_hash, v_signature, p_metadata
    );

    IF p_raise_on_failure THEN
      RAISE EXCEPTION 'rpc_replay_guard_violation:%', v_reason USING errcode = '42501';
    END IF;
    RETURN false;
  END IF;

  UPDATE public.rpc_nonce_registry
  SET status = 'consumed', consumed_at = v_now, last_seen_at = v_now
  WHERE id = v_row.id;

  PERFORM public.append_immutable_audit(
    'rpc_nonce_consumed', v_rpc_name, 'rpc', v_rpc_name,
    jsonb_build_object('request_id', v_request_id, 'nonce', v_nonce, 'action_scope', v_action_scope),
    'rpc_guard', v_actor_user_id, public.current_security_actor_role()
  );
  PERFORM public.log_security_metric(
    'rpc_nonce_consumed', 1, 'rpc_replay', v_actor_user_id,
    jsonb_build_object('rpc_name', v_rpc_name)
  );

  RETURN true;
END;
$function$;

commit;
