FROM dart:stable AS build
WORKDIR /app
COPY pubspec.* ./
RUN dart pub get
COPY . .
RUN dart compile exe bin/server.dart -o /out/scum-signal

FROM dart:stable
COPY --from=build /out/scum-signal /usr/local/bin/scum-signal
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/scum-signal"]
