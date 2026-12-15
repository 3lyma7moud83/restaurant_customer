# Customer Web navigation

The registry in lib/core/navigation/customer_web_router.dart defines public and protected destinations. The page builder in lib/main.dart resolves required resources. Existing app entry points navigate through CustomerWebRouter on the web.

A new navigable page needs a unique registered URL, an authentication requirement, parameter validation, direct navigation and refresh support, and navigation tests. Verify Back, Forward and the protected destination after login. Use actual browser links for shareable entry points. Keep credentials, personal information and checkout state out of URLs.

Cart checkout uses the current account and cart. The address picker remains a temporary sheet. Existing order and restaurant links resolve entities from the backend. Notification navigation uses the same protected order routes. Vercel rewrites direct document requests to the Flutter entry point.
