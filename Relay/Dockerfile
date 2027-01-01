FROM node:24-alpine
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --ignore-scripts
COPY src ./src
USER node
ENV PORT=47921 SKYPORT_TLS=1 BIND_ADDRESS=0.0.0.0
EXPOSE 47921
CMD ["node", "src/main.ts"]
