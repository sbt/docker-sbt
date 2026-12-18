#
# Scala and sbt Dockerfile
#
# https://github.com/sbt/docker-sbt
#
# Based on the size-compact GraalVM Community JDK image (ghcr.io/graalvm/jdk-community).
# This is the GraalVM JDK only: it does NOT include native-image or the polyglot
# tooling. If you need native-image, use the graalvm-community image instead.
#

# Pull base image
ARG BASE_IMAGE_TAG
FROM ghcr.io/graalvm/jdk-community:${BASE_IMAGE_TAG:-21.0.2-ol9}

# Env variables
ARG SCALA_VERSION
ENV SCALA_VERSION=${SCALA_VERSION:-3.3.7}
ARG SBT_VERSION
ENV SBT_VERSION=${SBT_VERSION:-1.12.11}
ENV JAVA_OPTS=-XX:+UseG1GC
ARG USER_ID
ENV USER_ID=${USER_ID:-1001}
ARG GROUP_ID
ENV GROUP_ID=${GROUP_ID:-1001}

# Install dependencies
# curl, tar and gzip for downloading and unpacking sbt and scala (the compact
# image may not ship them); ps for scala3 https://github.com/VirtusLab/scala-cli/issues/3130
# git and rpm for sbt-native-packager (see https://github.com/sbt/docker-sbt/pull/114)
RUN \
  microdnf -y install curl tar gzip procps git rpm && \
  rm -rf /var/cache/dnf/* && \
  microdnf clean all

# Distrust the compromised eMudhra/emSign CAs (CVE-2026-91403, see
# https://github.com/sbt/docker-sbt/issues/449), first in the system trust store
# (curl, git, ...). Both steps fail the build if any are left and are a no-op
# once the base image ships a fixed trust store.
# Blocklisted so they stay out when update-ca-trust regenerates the stores.
RUN \
  n=0 && \
  trust list --filter=ca-anchors \
    | awk '/^pkcs11:/ { u = $0 } /^ *label: (emSign|AAA Certificate Services)/ { print u }' \
    | while IFS= read -r uri; do \
        n=$((n + 1)) && \
        trust extract --format=pem-bundle --filter="$uri" "/etc/pki/ca-trust/source/blocklist/emudhra-$n.pem"; \
      done && \
  update-ca-trust && \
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

# Install sbt. Fail if sbt-launch.jar is missing: sbt would download it on every
# run instead.
RUN \
  curl -fsSL -o /tmp/sbt.tgz "https://github.com/sbt/sbt/releases/download/v$SBT_VERSION/sbt-$SBT_VERSION.tgz" && \
  tar xfz /tmp/sbt.tgz -C /usr/share && \
  rm /tmp/sbt.tgz && \
  test -f /usr/share/sbt/bin/sbt-launch.jar && \
  chown -R root:root /usr/share/sbt && \
  chmod -R 755 /usr/share/sbt && \
  ln -s /usr/share/sbt/bin/sbt /usr/local/bin/sbt

# Add and use user sbtuser
RUN groupadd --gid $GROUP_ID sbtuser && useradd --gid $GROUP_ID --uid $USER_ID sbtuser --shell /bin/bash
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

# Prepare sbt (warm cache)
# The warmup downloads from Maven Central, which throttles shared CI IPs
# (HTTP 429, Retry-After ~60s), so it is retried after a pause.
RUN \
  umask 0002 && \
  sbt --script-version && \
  mkdir -p project && \
  echo "scalaVersion := \"${SCALA_VERSION}\"" > build.sbt && \
  echo "sbt.version=${SBT_VERSION}" > project/build.properties && \
  echo "// force sbt compiler-bridge download" > project/Dependencies.scala && \
  echo "case object Temp" > Temp.scala && \
  for i in 1 2 3; do \
    sbt compile && break; \
    if [ "$i" = 3 ]; then echo "sbt warmup failed 3 times, giving up"; exit 1; fi; \
    echo "sbt warmup failed (attempt $i of 3), retrying in 90s"; sleep 90; \
  done && \
  rm -r project && rm build.sbt && rm Temp.scala && rm -r target

# Link everything into root as well
# This allows users of this container to choose, whether they want to run the container as sbtuser (non-root) or as root
USER root
RUN \
  rm -rf /tmp/..?* /tmp/.[!.]* * && \
  ln -s /home/sbtuser/.cache /root/.cache && \
  ln -s /home/sbtuser/.sbt /root/.sbt && \
  if [ -d "/home/sbtuser/.ivy2" ]; then ln -s /home/sbtuser/.ivy2 /root/.ivy2; fi

# Switch working directory back to root
## Users wanting to use this container as non-root should combine the two following arguments
## -u sbtuser
## -w /home/sbtuser
WORKDIR /root

CMD ["sbt"]
