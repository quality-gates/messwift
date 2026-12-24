# Runtime image: docker build -t messwift . && docker run --rm -v "$PWD":/code messwift /code/Sources text swift --ignore-tests
FROM swift:6.0-noble AS build
WORKDIR /src
COPY Package.swift Package.resolved ./
RUN swift package resolve
COPY Sources ./Sources
COPY Tests ./Tests
RUN swift build -c release --product messwift

FROM swift:6.0-noble-slim
WORKDIR /code
COPY --from=build /src/.build/release/messwift /usr/local/bin/messwift
ENTRYPOINT ["messwift"]
CMD ["--help"]
