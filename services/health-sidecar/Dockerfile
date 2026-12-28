#Traer una imagen de .NET 8.0 para compilar
FROM mcr.microsoft.com/dotnet/sdk:8.0-alpine AS build
WORKDIR /src

COPY health-sidecar/health-sidecar.csproj health-sidecar/
RUN dotnet restore health-sidecar/health-sidecar.csproj

COPY health-sidecar/ health-sidecar/
RUN dotnet publish health-sidecar/health-sidecar.csproj -c Release -o /app --no-restore

#Traer imagen para usarla ya para publicar
FROM mcr.microsoft.com/dotnet/aspnet:8.0-alpine
WORKDIR /app
ENV ASPNETCORE_HTTP_PORTS=8081

EXPOSE 8081

COPY --from=build /app .

# Minimo privilegio: el usuario "app" (UID 1654) viene creado en la imagen base
USER app

# Solo lo usa Docker (local): Azure Container Apps ignora HEALTHCHECK y usa las probes de Terraform.
# wget viene incluido en la imagen alpine
HEALTHCHECK --interval=15s --timeout=5s --start-period=60s --retries=3 \
  CMD wget -qO- http://127.0.0.1:8081/health || exit 1

ENTRYPOINT ["dotnet", "health-sidecar.dll"]
