# syntax=docker/dockerfile:1

# ---- 1. dependencies, cached until the lockfile changes ----
FROM node:22-alpine AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci

# ---- 2. production build ----
# next.config.ts sets output: "standalone", so the build produces a small
# self-contained server in .next/standalone (only the files it needs).
FROM deps AS build
ENV NEXT_TELEMETRY_DISABLED=1
COPY . .
RUN npm run build

# ---- 3. the image that actually runs ----
FROM node:22-alpine AS runtime
# HOSTNAME=0.0.0.0 makes the server bind to all interfaces. Inside Kubernetes
# the HOSTNAME variable is set to the pod name, and the standalone server would
# otherwise listen on that.
ENV NODE_ENV=production \
    NEXT_TELEMETRY_DISABLED=1 \
    PORT=3000 \
    HOSTNAME=0.0.0.0
WORKDIR /app

# The standalone output does not include static assets or public/; copy them in.
COPY --from=build --chown=node:node /app/.next/standalone ./
COPY --from=build --chown=node:node /app/.next/static ./.next/static
COPY --from=build --chown=node:node /app/public ./public

# Never run as root.
USER node
EXPOSE 3000

# Run node directly so SIGTERM reaches the server.
CMD ["node", "server.js"]
