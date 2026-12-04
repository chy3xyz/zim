# Admin console image.
#
#   docker build -t zim-admin:latest ui/admin
#
# Both stages are pinned to a fixed minor/patch tag: a rebuild resolves the
# same base OS packages. Runtime uses the unprivileged nginx image (uid 101)
# and listens on 8080 — never bind <1024 as non-root.

FROM node:20.11.0-alpine3.19 AS builder

WORKDIR /app

# Lockfile-only install first: dependency layers stay cached across source
# edits and the build fails if pnpm-lock.yaml and package.json drift.
COPY package.json pnpm-lock.yaml .npmrc* ./
RUN corepack enable \
 && corepack prepare pnpm@9.12.1 --activate \
 && pnpm install --frozen-lockfile

COPY . .
RUN pnpm run build

FROM nginxinc/nginx-unprivileged:1.27-alpine AS runtime

# The unprivileged image runs as uid 101 (`nginx`); state the intent again so
# scanners see a non-root USER as the final instruction.
USER 101

COPY --from=builder /app/nginx.conf /etc/nginx/conf.d/default.conf
COPY --from=builder /app/dist /usr/share/nginx/html/

EXPOSE 8080

CMD ["nginx", "-g", "daemon off;"]
