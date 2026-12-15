# Use a multi-stage build to reduce the size of the final image
# The builder will install curl, bc and ca-certificates which are needed to install sbt.
# The final image will only contain bash, git, rpm and sbt.

ARG BASE_IMAGE_TAG
FROM eclipse-temurin:${BASE_IMAGE_TAG:-21.0.2_13-jdk-alpine} AS builder

ARG SCALA_VERSION=3.4.0
ARG SBT_VERSION=1.10.7
ARG USER_ID=1001
ARG GROUP_ID=1001

# Install dependencies
RUN apk add wget ca-certificates bash curl bc

# Update certificates, still needed?
RUN update-ca-certificates

# Install sbt. Downloaded to a file first: in `curl | tar` the exit status is
# tar's, so a failed download would not fail the build.
RUN \
    curl -fsSL -o /tmp/sbt.tgz https://github.com/sbt/sbt/releases/download/v$SBT_VERSION/sbt-$SBT_VERSION.tgz && \
    tar xfz /tmp/sbt.tgz -C /usr/local && \
    rm /tmp/sbt.tgz && \
    test -f /usr/local/sbt/bin/sbt-launch.jar && \
    ln -s /usr/local/sbt/bin/* /usr/local/bin/ && \
    sbt --script-version

# Start a new stage for the final image
FROM eclipse-temurin:${BASE_IMAGE_TAG:-21.0.2_13-jdk-alpine}

ARG SCALA_VERSION=3.4.0
ARG SBT_VERSION=1.9.9
ARG USER_ID=1001
ARG GROUP_ID=1001

RUN apk add --no-cache bash git rpm

# Distrust the compromised eMudhra/emSign CAs (CVE-2026-91403, see
# https://github.com/sbt/docker-sbt/issues/449), first in the system trust store
# (curl, git, ...). Both steps fail the build if any are left and are a no-op
# once the base image ships a fixed trust store.
# Deselected in ca-certificates.conf so they stay out when the bundle is rebuilt.
RUN \
  sed -i -E 's#^mozilla/(emSign_.*|AAA_Certificate_Services\.crt)$#!&#' /etc/ca-certificates.conf && \
  update-ca-certificates && \
  trust list --filter=ca-anchors > /tmp/anchors.txt && \
  ! grep -E '^ *label: (emSign|AAA Certificate Services)' /tmp/anchors.txt && \
  rm /tmp/anchors.txt

# Then in the JDK's own trust store, which the JVM reads instead of the system
# one (except on Amazon Linux, where it is generated from it). Also drop the
# Sectigo "AAA Certificate Services" cross-sign root, which some JDKs still ship
# (current Sectigo chains end at USERTrust instead). Matched by owner because
# the aliases differ per vendor.
RUN \
  keytool -list -v -cacerts -storepass changeit \
    | awk -F': ' '/^Alias name:/ { a = $2 } /^Owner:/ && /emSign|CN=AAA Certificate Services/ { print a }' \
    | while IFS= read -r alias; do keytool -delete -cacerts -storepass changeit -alias "$alias"; done && \
  keytool -list -v -cacerts -storepass changeit > /tmp/cacerts.txt && \
  ! grep -E '^Owner: .*(emSign|CN=AAA Certificate Services)' /tmp/cacerts.txt && \
  rm /tmp/cacerts.txt

COPY --from=builder /usr/local/sbt /usr/local/sbt
COPY --from=builder /usr/local/bin/sbt /usr/local/bin/sbt

# Add and use user sbtuser
RUN addgroup -g $GROUP_ID sbtuser && adduser -D -u $USER_ID -G sbtuser sbtuser
ENV HOME=/home/sbtuser
# Allow running the image as an arbitrary uid (not only sbtuser): own sbtuser's
# home by the root group (gid 0, which `docker run -u <uid>` joins by default)
# and set the setgid bit, so files written by the warm cache below inherit gid 0;
# with `umask 0002` there they are created group-writable (no recursive chmod,
# which would copy the whole cache into a new layer).
RUN mkdir -p /home/sbtuser && chown sbtuser:0 /home/sbtuser && chmod 2775 /home/sbtuser
USER sbtuser

# Switch working directory
WORKDIR /home/sbtuser

# Prepare sbt. For fat images (a Scala version is set) compile a tiny project so
# the Scala compiler + bridge are cached. Light images pass an empty SCALA_VERSION:
# they ship sbt pre-installed but unwarmed (the user's project/build.properties
# picks the sbt version at runtime anyway), so we only create ~/.sbt and ~/.cache,
# which the root symlinks below point at. The dirs must exist or those symlinks
# dangle and `docker run ... sbt` fails as root in the launcher (see #401).
RUN \
  umask 0002 && \
  if [ -n "${SCALA_VERSION}" ]; then \
    mkdir -p project && \
    echo "scalaVersion := \"${SCALA_VERSION}\"" > build.sbt && \
    echo "sbt.version=${SBT_VERSION}" > project/build.properties && \
    echo "// force sbt compiler-bridge download" > project/Dependencies.scala && \
    echo "case object Temp" > Temp.scala && \
    sbt sbtVersion && \
    sbt compile && \
    rm -r project && rm build.sbt && rm Temp.scala && rm -r target ; \
  else \
    mkdir -p .sbt .cache ; \
  fi

# Link everything into root as well
# This allows users of this container to choose, whether they want to run the container as sbtuser (non-root) or as root
USER root
RUN \
  rm -rf /tmp/..?* /tmp/.[!.]* * && \
  if [ -d "/home/sbtuser/.cache" ]; then ln -s /home/sbtuser/.cache /root/.cache; fi && \
  if [ -d "/home/sbtuser/.sbt" ]; then ln -s /home/sbtuser/.sbt /root/.sbt; fi && \
  if [ -d "/home/sbtuser/.ivy2" ]; then ln -s /home/sbtuser/.ivy2 /root/.ivy2; fi

# Switch working directory back to root
## Users wanting to use this container as non-root should combine the two following arguments
## -u sbtuser
## -w /home/sbtuser
WORKDIR /root

CMD ["sbt"]
