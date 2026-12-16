FROM golang:1.25-alpine AS certs
FROM scratch
COPY --from=certs /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --chmod=0555 bin/api /api
COPY --chmod=0555 bin/invite /invite
USER 65532:65532
ENTRYPOINT ["/api"]
