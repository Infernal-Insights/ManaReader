FROM dart:3.12.1 AS builder
WORKDIR /src/packages/manashelf_server
COPY packages/mana_core/pubspec.yaml ../mana_core/
COPY packages/manashelf_server/pubspec.yaml packages/manashelf_server/pubspec.lock ./
RUN dart pub get --enforce-lockfile --no-precompile
COPY packages/mana_core/lib/*.dart ../mana_core/lib/
COPY packages/manashelf_server/lib/*.dart lib/
COPY packages/manashelf_server/bin/shelf.dart bin/
RUN dart compile exe bin/shelf.dart -o /shelf \
 && mkdir -p /empty/data /empty/books /empty/tmp \
 && chown 10001:10001 /empty/data /empty/tmp \
 && chmod 700 /empty/data /empty/tmp

FROM scratch
LABEL org.opencontainers.image.title="ManaShelf" \
      org.opencontainers.image.description="A home library server with a web console and paired Mana Reader sync" \
      org.opencontainers.image.source="https://github.com/Infernal-Insights/ManaReader" \
      org.opencontainers.image.documentation="https://github.com/Infernal-Insights/ManaReader/blob/main/docs/headless-linux.md" \
      org.opencontainers.image.licenses="MIT"
COPY --from=builder /runtime/ /
COPY --from=builder --chown=10001:10001 /empty/ /
COPY --from=builder /shelf /shelf
COPY packages/manashelf_server/web/index.html packages/manashelf_server/web/app.css packages/manashelf_server/web/app.js /web/
COPY assets/manashelf.png assets/fonts/dm-sans.ttf assets/fonts/fraunces.ttf /web/
COPY site/assets/fonts/dm-sans-LICENSE.txt site/assets/fonts/fraunces-LICENSE.txt /licenses/
COPY LICENSE /licenses/ManaShelf-LICENSE
USER 10001:10001
EXPOSE 49736/tcp 49737/tcp
HEALTHCHECK --interval=30s --timeout=8s --start-period=45s CMD ["/shelf", "health"]
ENTRYPOINT ["/shelf"]
CMD ["serve"]
