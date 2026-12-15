# Customer Web routing

Every new navigable page must have a unique URL pattern and a registered CustomerRoute. Assign its authentication requirement and validate every parameter and the resource scope before rendering protected content. Support direct navigation, refresh, browser history and links that can open in another tab. Add routing tests for valid and invalid parameters, permissions, and direct entry.

Use CustomerWebRouter for Web page navigation and keep mobile navigation working. URL parameters are limited to entity identifiers. Resolve customer ownership from the authenticated account and existing backend rules. Never write authentication credentials, personal information or checkout state into the URL.

Dialogs and transient sheets may remain local. Document deliberate aliases and mobile-only or unused widgets in the routing inventory test. Keep the Vercel SPA rewrite and test paths against the release build.
