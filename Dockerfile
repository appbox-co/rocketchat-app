# Preserve the released MongoDB, volumes, supervisor and Appbox lifecycle.
FROM repo.cylo.net/rocketchat@sha256:a1f99468372b63ce2495956e1bceed024ceebc76b84f5750a100d9924473334f
ENV RC_VERSION=8.9.3 NODE_VERSION=24.24.0
RUN rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack \
 && curl -fsSL "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.gz" -o /tmp/node.tgz \
 && tar -xzf /tmp/node.tgz -C /usr/local --strip-components=1 \
 && rm /tmp/node.tgz
RUN apt-get update \
 && apt-get install -y --no-install-recommends g++ make python3 \
 && rm -rf /var/lib/apt/lists/*
COPY scripts/npm-failure.py /usr/local/bin/rocketchat-npm-failure.py
RUN curl -fsSL "https://releases.rocket.chat/${RC_VERSION}/download" -o /tmp/rocket.chat.tgz \
 && rm -rf /app/bundle \
 && tar -xzf /tmp/rocket.chat.tgz -C /app \
 && rm /tmp/rocket.chat.tgz \
 && cd /app/bundle/programs/server \
 && (npm install --loglevel verbose --cache /tmp/rocketchat-npm-cache || { python3 /usr/local/bin/rocketchat-npm-failure.py; exit 1; }) \
 && chown -R appbox:appbox /app \
 && rm -rf /var/lib/apt/lists/* \
 && npm cache clean --force
# Startup commands must not expand credentials into logs.
RUN sed -i '/^set -x$/d' /etc/my_init.d/19_mongo_upgrade.sh /etc/my_init.d/30_rocketchat.sh /scripts/mongodb.sh \
 && rm -f /usr/local/bin/deno
# Remove inherited build caches before startup recursively sets workspace ownership.
RUN rm -rf /home/appbox/rocketchat/.cache /home/appbox/rocketchat/.npm \
 /home/appbox/.npm /root/.cache/node-gyp /tmp/rocketchat-npm-cache

COPY scripts/01_detect_existing_database.sh /etc/my_init.d/01_detect_existing_database.sh
COPY scripts/30_rocketchat.sh /etc/my_init.d/30_rocketchat.sh
RUN chmod +x /etc/my_init.d/01_detect_existing_database.sh /etc/my_init.d/30_rocketchat.sh

# The installed callback is sent by a runit service after my_init.d, never
# from 30_rocketchat.sh itself.
ADD scripts/appbox-installed-callback /usr/local/bin/appbox-installed-callback
ADD scripts/appbox-callback.run /etc/service/appbox-callback/run
RUN chmod 755 /usr/local/bin/appbox-installed-callback /etc/service/appbox-callback/run
