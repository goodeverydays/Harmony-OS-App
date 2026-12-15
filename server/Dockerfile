FROM scratch
COPY --chmod=0555 bin/api /api
COPY --chmod=0555 bin/invite /invite
USER 65532:65532
ENTRYPOINT ["/api"]
