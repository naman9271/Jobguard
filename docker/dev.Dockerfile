ARG RUBY_VERSION=3.4
FROM ruby:${RUBY_VERSION}-bookworm
ARG UID=1000
ARG GID=1000
RUN groupadd --gid ${GID} dev \
  && useradd --uid ${UID} --gid ${GID} --create-home dev \
  && mkdir -p /bundle /work \
  && chown -R dev:dev /bundle /work
ENV BUNDLE_PATH=/bundle \
    BUNDLE_APP_CONFIG=/bundle/config \
    LANG=C.UTF-8
USER dev
WORKDIR /work
