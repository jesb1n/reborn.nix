# care-plugs-fe:local — nginx serving every frontend plug under
# /mfe-plugs/<slug>/. The build context is assembled by
# `just care-plugs-fe-image` (html/ holds each plug's dist/).
FROM nginx:stable-alpine
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY html /usr/share/nginx/html
# docker build --output creates each plug directory 0700; nginx's worker user
# needs to read them.
RUN chmod -R a+rX /usr/share/nginx/html
