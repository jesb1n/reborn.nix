# Builds one frontend plug (module-federation remote) and exports its dist/.
# Run once per fe-plugs.json entry by `just care-plugs-fe-image`, with
# --output type=local. ref must be a full commit SHA or a branch/tag name.
FROM node:22-bookworm-slim AS build
ARG REPO
ARG REF
ARG DIR=.
ARG SLUG
ADD https://github.com/${REPO}.git#${REF} /src
WORKDIR /src/${DIR}
# --base must equal the path Traefik routes to the plugs-fe pod: the federation
# runtime resolves chunk and CSS URLs against it.
RUN npm ci --ignore-scripts && npm run build -- --base=/mfe-plugs/${SLUG}/ --outDir=/dist

FROM scratch
COPY --from=build /dist /
