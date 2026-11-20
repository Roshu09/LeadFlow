# syntax=docker/dockerfile:1

# ---- 1. all dependencies (dev included), cached until the lockfile changes ----
FROM node:22-alpine AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci

# ---- 2. compile TypeScript to dist/ ----
FROM deps AS build
COPY tsconfig.json ./
COPY src ./src
RUN npm run build

# ---- 3. production dependencies only ----
FROM node:22-alpine AS prod-deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev && npm cache clean --force

# ---- 4. the image that actually runs ----
FROM node:22-alpine AS runtime
ENV NODE_ENV=production
WORKDIR /app

# migrations/ must sit next to dist/ because migrate.js reads ./migrations
# relative to the working directory.
COPY --from=prod-deps --chown=node:node /app/node_modules ./node_modules
COPY --from=build --chown=node:node /app/dist ./dist
COPY --chown=node:node migrations ./migrations
COPY --chown=node:node package.json ./

# Declared last so a new version string does not invalidate the layers above.
# The pipeline passes the git commit SHA, and /version reports it.
ARG APP_VERSION=dev
ENV APP_VERSION=$APP_VERSION \
    PORT=3001

# Never run as root. The official image ships an unprivileged "node" user.
USER node
EXPOSE 3001

# Run node directly (not "npm start") so SIGTERM reaches the app and the
# graceful shutdown in server.ts actually runs.
CMD ["node", "dist/server.js"]

# The migration Job reuses this image with a different command:
#   node dist/migrate.js
