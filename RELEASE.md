Rocket.Chat 8.9.3 LTS

Updates Rocket.Chat from 8.9.0 to 8.9.3, which includes the upstream security hotfixes of 6 November and 22 December 2026, and Node.js from 24.15.0 to 24.24.0 (security release of 7 December 2026, inside the `>=24.15.0 <25` range Rocket.Chat supports).

8.9.3 stays on the LTS line. Rocket.Chat 9.x limits LDAP, SAML and custom OAuth logins to paid plans, so moving to it needs a separate decision.

The image extends the exact published Appbox 8.8.0 image, as 8.9.0 did, so MongoDB 8.0, volume paths and lifecycle behavior remain compatible and layers do not pile up. Deno is removed because 8.9.x uses Node.js for Marketplace apps. Startup tracing is disabled to keep expanded credentials out of logs.

The installed callback is now sent by the `appbox-callback` runit service after startup (branch `fix/nonblocking-install-callback`), so an unreachable API can no longer stop the container and repeat the setup.

Release gate: callback tests, fresh installation with admin login, restart, upgrade from 8.9.0 with persistent MongoDB data, and an authenticated registry check before publication. The upgrade test checks a database record, workspace identity and admin login.

On upgrade, the existing MongoDB data is detected before initialization. Workspace identity and cloud registration settings are preserved even though the old setup marker is outside the persistent mounts.
