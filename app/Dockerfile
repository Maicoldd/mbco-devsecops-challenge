# syntax=docker/dockerfile:1

# ============================================================
# Stage 1: Build (Maven 3.9.x + Java 21)
# ============================================================
FROM maven:3.9.9-eclipse-temurin-21 AS build
WORKDIR /workspace

# Cachear dependencias en una capa separada del codigo fuente
COPY pom.xml .
RUN --mount=type=cache,target=/root/.m2 mvn -B -q dependency:go-offline

COPY src ./src
RUN --mount=type=cache,target=/root/.m2 mvn -B package -DskipTests

# Extraer el jar en capas (dependencias / loader / aplicacion)
# para maximizar el cacheo de capas Docker entre builds
RUN java -Djarmode=tools -jar target/hello-mibanco-1.0.0.jar extract --layers --launcher --destination extracted

# ============================================================
# Stage 2: Runtime (JRE minimo, usuario no-root)
# ============================================================
FROM eclipse-temurin:21-jre-alpine AS runtime

# UID/GID numericos para que kubelet pueda verificar runAsNonRoot
RUN apk upgrade --no-cache \
    && addgroup -S -g 1001 spring && adduser -S -u 1001 -G spring spring
WORKDIR /app

COPY --from=build /workspace/extracted/dependencies/ ./
COPY --from=build /workspace/extracted/spring-boot-loader/ ./
COPY --from=build /workspace/extracted/snapshot-dependencies/ ./
COPY --from=build /workspace/extracted/application/ ./

USER 1001:1001
EXPOSE 8080

ENTRYPOINT ["java", "org.springframework.boot.loader.launch.JarLauncher"]
