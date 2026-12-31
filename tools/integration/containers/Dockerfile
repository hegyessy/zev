# This is the disposable Linux test environment, not an application recipe.
FROM erlang:28.4.1
RUN apt-get update && apt-get install -y --no-install-recommends busybox \
    && rm -rf /var/lib/apt/lists/*
ARG VERIFY_UID=1000
ARG VERIFY_GID=1000
RUN if ! getent group "$VERIFY_GID" >/dev/null; then groupadd --gid "$VERIFY_GID" verify; fi \
    && useradd --uid "$VERIFY_UID" --gid "$VERIFY_GID" --create-home verify
WORKDIR /checkout
COPY --chown=${VERIFY_UID}:${VERIFY_GID} . .
RUN chown "$VERIFY_UID:$VERIFY_GID" /checkout
USER verify
# The build context omits .git, but package checks list source files through Git.
RUN git init --quiet && git add --all --force
CMD ["escript", "scripts/test_containers", "--linux"]
