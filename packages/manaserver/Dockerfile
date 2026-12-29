FROM dart:3.12.1 AS builder
WORKDIR /src/packages/manaserver
COPY packages/mana_core/pubspec.yaml ../mana_core/
COPY packages/manaserver/pubspec.yaml packages/manaserver/pubspec.lock ./
RUN dart pub get --enforce-lockfile --no-precompile
COPY packages/mana_core/lib/*.dart ../mana_core/lib/
COPY packages/manaserver/lib/*.dart lib/
COPY packages/manaserver/bin/manaserver.dart bin/
RUN dart compile exe bin/manaserver.dart -o /manaserver \
 && mkdir -p /empty/data /empty/books /empty/tmp \
 && chown 10001:10001 /empty/data /empty/tmp \
 && chmod 700 /empty/data /empty/tmp

FROM scratch
LABEL org.opencontainers.image.title="Mana Server" \
      org.opencontainers.image.description="Library server and web console. Deploy with Docker Compose and Ollama." \
      org.opencontainers.image.source="https://github.com/ManaReader/ManaServer" \
      org.opencontainers.image.documentation="https://github.com/ManaReader/ManaServer/blob/main/docs/headless-linux.md" \
      org.opencontainers.image.licenses="MIT"
COPY --from=builder /runtime/ /
COPY --from=builder --chown=10001:10001 /empty/ /
COPY --from=builder /manaserver /manaserver
COPY packages/manaserver/web/index.html packages/manaserver/web/app.css packages/manaserver/web/app.js /web/
COPY assets/manaserver.png assets/fonts/dm-sans.ttf assets/fonts/fraunces.ttf /web/
COPY site/assets/fonts/dm-sans-LICENSE.txt site/assets/fonts/fraunces-LICENSE.txt /licenses/
COPY LICENSE /licenses/ManaServer-LICENSE
USER 10001:10001
EXPOSE 49736/tcp 49737/tcp
HEALTHCHECK --interval=30s --timeout=8s --start-period=45s CMD ["/manaserver", "health"]
ENTRYPOINT ["/manaserver"]
CMD ["serve"]
