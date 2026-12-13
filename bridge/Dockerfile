FROM node:22-bookworm-slim

WORKDIR /app

ENV NODE_ENV=production \
    PORT=8787 \
    BIND_HOST=0.0.0.0 \
    DATA_DIR=/data \
    SQLITE_COMPRESS=1 \
    PLAYWRIGHT_BROWSERS_PATH=/ms-playwright

COPY package.json ./
RUN npm install --omit=dev --no-audit --no-fund \
    && npx playwright install --with-deps firefox \
    && apt-get autoremove -y \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/* /root/.npm /root/.cache

COPY shared ./shared
COPY src ./src

VOLUME ["/data"]
EXPOSE 8787

CMD ["node", "src/bootstrap.mjs"]
