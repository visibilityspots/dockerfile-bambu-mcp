# schwarztim/bambu-mcp publishes no image, so this repo builds one.
#
# Pinned to a commit: upstream has no tags, and a floating branch would make the image
# non-reproducible. The version in upstream's package.json at that commit is the
# version of this image (v<version>-<build>).
FROM node:22-slim AS builder

ARG BAMBU_MCP_REF=c8be0141c61289677f1e2f8469f630b3f83065e1

# git is only needed to fetch the pinned source; it stays out of the final image.
RUN apt-get update \
 && apt-get install -y --no-install-recommends git ca-certificates \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /src
RUN git clone https://github.com/schwarztim/bambu-mcp.git . \
 && git checkout "${BAMBU_MCP_REF}"

# cloud_print: the one local addition. The firmware rejects print.project_file over
# LAN from unsigned clients, so starting a print goes through a boocloud-bridge
# sidecar instead (see patches/cloud-print.ts). `git apply` fails the build loudly
# when a bump moves the lines it touches, rather than silently dropping the tool.
COPY patches/ /patches/
RUN cp /patches/cloud-print.ts src/tools/cloud-print.ts \
 && git apply /patches/register-cloud-print.patch

# The lockfile is committed upstream, so `npm ci` is reproducible. devDependencies
# are needed for `npm run build` (tsc) and pruned straight after.
# `npm update` then moves the runtime dependencies to the newest release inside the
# ranges upstream's package.json allows: upstream's lockfile lags behind patch
# releases that fix CVEs Trivy flags (proxy-addr, cross-spawn, ws, hono, qs, ...).
# The ranges still bound it, so this is the same set of packages, only patched.
RUN npm ci \
 && npm run build \
 && npm prune --omit=dev \
 && npm update --omit=dev

FROM node:22-slim AS production

ENV NODE_ENV=production

# Upstream speaks stdio only: src/index.ts ends in `new StdioServerTransport()`.
# That is right for a desktop client that spawns the process, not for a client that
# connects to a URL over the network. mcp-proxy spawns the stdio server and fronts it
# with streamable-http, which leaves upstream's source untouched.
#
# npm itself is only needed for that install. Its bundled dependencies (tar,
# sigstore, cross-spawn, ...) were most of Trivy's findings on this image, and
# nothing runs npm at runtime, so it is removed afterwards.
RUN npm install -g mcp-proxy@6.7.11 \
 && npm cache clean --force \
 && rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack \
      /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack

# unzip is how upstream tells a sliced 3MF from an unsliced one (is3mfSliced runs
# `unzip -l` and looks for plate_N.gcode). Without it the check silently returns
# false, so makerworld_print tries to re-slice a finished file and gives up.
#
# curl is the FTPS upload that actually works. Upstream tries basic-ftp first with
# `secure: true`, which is explicit TLS (AUTH TLS); the printer speaks implicit FTPS
# on :990, so that times out and the code falls back to `curl ftps://…`. Without curl
# in the image that fallback dies with "spawn curl ENOENT".
RUN apt-get update \
 && apt-get upgrade -y \
 && apt-get install -y --no-install-recommends unzip curl ca-certificates \
 && rm -rf /var/lib/apt/lists/*

# No useradd here: node:22-slim already ships a `node` user at UID 1000, so creating
# one fails with "useradd: UID 1000 is not unique". Reuse it.
WORKDIR /app
COPY --from=builder /src/dist ./dist
COPY --from=builder /src/node_modules ./node_modules
COPY --from=builder /src/package.json ./

# Upstream's default save folder is ~/Downloads: camera_snapshot, camera_record,
# makerworld_download and the print monitor all write there when no path is given.
# node:22-slim has no /home/node/Downloads, and camera_snapshot writes from inside a
# socket callback, so the ENOENT is uncaught and takes the whole MCP down (mcp-proxy
# stays up and answers every call with "Not connected").
# Point ~/Downloads at /data, the print-file volume in the Nomad job, so default saves
# land somewhere a person can reach. /data is created here too, owned by node, so the
# default still works when nothing is mounted there.
RUN mkdir -p /data \
 && chown node:node /data \
 && ln -s /data /home/node/Downloads

USER node
EXPOSE 8080

# mcp-proxy's yargs parser is wired with .env("MCP_PROXY"), so every flag also reads
# from an env var: MCP_PROXY_API_KEY sets --apiKey without putting the key in the
# process list, and MCP_PROXY_PORT / MCP_PROXY_STREAM_ENDPOINT override the rest.
# --server stream drops the legacy /sse leg.
CMD ["mcp-proxy", "--server", "stream", "--", "node", "/app/dist/index.js"]
