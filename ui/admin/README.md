# zim Admin Console

The web console for managing a zim deployment. It is based on
[Ant Design Pro](https://pro.ant.design/) and talks to the zim HTTP API.

## Requirements

- Node.js 20+
- pnpm 9+
- A running zim server (HTTP `:10000`, WebSocket `:10001`)

## Configure

Edit `src/config/index.ts` and point the API/WS URLs at your zim instance:

```ts
export const API_URL = 'http://your-server-ip:10000';
export const WS_URL = 'ws://your-server-ip:10001';
```

zim does not run the separate `open-im-chat` service on ports 10008/10009.
Pages backed by the zim admin surface (login, registration toggle, user
blocks, app versions, default friends/groups, notification accounts) work
against `:10000`; pages that require the full `open-im-chat` API are not
available yet. See the root [README](../../README.md) and
[docs/ROADMAP.md](../../docs/ROADMAP.md).

The admin login uses the zim admin credential (`[admin] secret`, falling back
to `[jwt] secret`) to obtain an admin token (`POST /admin/login` or
`POST /auth/get_admin_token`). Since Phase 121 the admin token is the single
credential on every admin endpoint; the old `X-Admin-Secret` header is
accepted but ignored.

## Develop

```bash
pnpm install
pnpm start          # dev server
pnpm build          # production bundle
```

The production image uses an unprivileged nginx; see `Dockerfile` and
`nginx.conf` in this directory.

## License

MIT for this console; Ant Design Pro and other dependencies retain their own
licenses. See [NOTICE.md](NOTICE.md).
