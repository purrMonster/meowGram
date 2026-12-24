# syntax=docker/dockerfile:1
FROM golang:1.27.1 AS previous-build
WORKDIR /src
COPY --from=previous server/ ./
RUN CGO_ENABLED=0 go build -trimpath -o /previous-server ./cmd/server

FROM golang:1.27.1 AS current-build
WORKDIR /src
COPY --from=r2 server/ ./
RUN CGO_ENABLED=0 go build -trimpath -o /current-server ./cmd/server

FROM golang:1.27.1 AS test-build
WORKDIR /src
COPY server/ ./
RUN CGO_ENABLED=0 go test -c -o /rollback.test ./integration && CGO_ENABLED=0 go build -trimpath -o /v3-server ./cmd/server

FROM postgres:16-alpine
COPY --from=previous-build /previous-server /previous-server
COPY --from=previous-build /src/migrations /previous-migrations
COPY --from=current-build /current-server /current-server
COPY --from=test-build /rollback.test /rollback.test
# "previous" (v1.1.0) and "current" (v2.0.0) come from their tags with their own
# migrations. Only v3 and the assertions come from this checkout.
COPY --from=current-build /src/migrations /current-migrations
COPY --from=test-build /v3-server /v3-server
COPY server/migrations /v3-migrations
COPY deploy/scripts/return_to_2.0.0.sql /return_to_2.0.0.sql
USER postgres
ENV MEOWGRAM_DISPOSABLE_ROLLBACK=1
ENTRYPOINT ["/rollback.test", "-test.v", "-test.run=^(TestReleaseRollback|TestV200Privacy|TestV3Return)$", "-test.timeout=240s"]
