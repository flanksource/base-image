FROM ubuntu:26.10@sha256:262df65c0ec6bf8d9dcc87454f4330a05fae4b97825f45854af3b136666584c2 AS installer-env
ENV DEBIAN_FRONTEND=noninteractive
ARG TARGETARCH
ENV PS_VERSION=7.6.11

RUN --mount=type=cache,target=/var/lib/apt \
    --mount=type=cache,target=/var/cache/apt \
    apt-get update \
    && apt-get install --no-install-recommends -y  curl less locales ca-certificates && \
    case "${TARGETARCH}" in \
      amd64) ARCH="x64"; PS_SHA256="8c0150127a24e1d2058b725d205fde9c64217934f9ff7bb1b5e14ccc68a2d798" ;; \
      arm64) ARCH="arm64"; PS_SHA256="92e565d57588b625d3f086b94101bc5b1250cc22d07f50b02b1f7313fee7ebb0" ;; \
      *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac && \
    curl --fail --location -o /tmp/powershell.tar.gz https://github.com/PowerShell/PowerShell/releases/download/v${PS_VERSION}/powershell-${PS_VERSION}-linux-${ARCH}.tar.gz && \
    echo "${PS_SHA256}  /tmp/powershell.tar.gz" | sha256sum --check --strict

FROM ubuntu:26.10@sha256:262df65c0ec6bf8d9dcc87454f4330a05fae4b97825f45854af3b136666584c2 AS base
WORKDIR /app

ARG TARGETARCH

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && \
  apt-get install -y curl unzip ca-certificates zip tzdata wget gnupg2 bzip2 apt-transport-https locales locales-all lsb-release git python3-crcmod python3-openssl --no-install-recommends  && \
  update-ca-certificates && \
  apt-get clean

RUN apt-get update && apt-get upgrade -y && \
  rm -Rf /var/lib/apt/lists/* && \
  apt-get clean

RUN locale-gen en_US.UTF-8
RUN update-locale LANG=en_US.UTF-8


RUN curl -sL https://github.com/flanksource/deps/releases/latest/download/deps-linux-${TARGETARCH}.tar.gz -o deps-linux-${TARGETARCH}.tar.gz  && \
  tar -xzf deps-linux-${TARGETARCH}.tar.gz -C /usr/bin && \
  rm deps-linux-${TARGETARCH}.tar.gz


RUN --mount=type=bind,target=. \
  --mount=type=secret,id=GITHUB_TOKEN,env=GITHUB_TOKEN \
  deps --no-progress install bun@stable uv@stable kubectl@stable jq yq sops stern/stern flux@stable helm@stable --bin-dir /usr/bin && \
  rm -rf /root/.deps
  
RUN if [ "${TARGETARCH}" = "amd64" ]; then \
        curl -L "https://github.com/brocode/fblog/releases/latest/download/fblog" -o /usr/bin/fblog && \
        chmod +x /usr/bin/fblog; \
    else \
        echo "fblog binary not available for $ARCH, building from source..." && \
        apt-get update && apt-get install -y build-essential --no-install-recommends && \
        curl https://sh.rustup.rs -sSf | sh -s -- -y && \
        $HOME/.cargo/bin/cargo install fblog && \
        mv $HOME/.cargo/bin/fblog /usr/bin/fblog && \
        apt-get autoremove build-essential -y && \
        apt-get clean && \
        $HOME/.cargo/bin/rustup self uninstall -y; \
    fi


ARG POWERSHELL_VERSION=7.6.11

# Define ENVs for Localization/Globalization
ENV DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=false
ENV LC_ALL=en_US.UTF-8
ENV LANG=en_US.UTF-8
ENV PS_INSTALL_FOLDER=/opt/powershell
ENV POWERSHELL_TELEMETRY_OPTOUT=1
ENV PSModuleAnalysisCachePath=/var/cache/microsoft/powershell/PSModuleAnalysisCache/ModuleAnalysisCache
ENV PS_VERSION=7.6.11
RUN --mount=from=installer-env,target=/mnt/pwsh,source=/tmp \
    --mount=type=cache,target=/var/lib/apt \
    --mount=type=cache,target=/var/cache/apt \
    apt-get update  && \
    apt-get install -y --no-install-recommends \
      less locales \
      gss-ntlmssp \
      libicu78 \
      libssl3 \
      libc6 \
      libgcc-s1 \
      libgssapi-krb5-2 \
      liblttng-ust1 \
      libstdc++6 \
      zlib1g && \
    mkdir -p /opt/powershell && \
    tar zxf /mnt/pwsh/powershell.tar.gz -C /opt/powershell && \
    chmod +x /opt/powershell/pwsh && \
    ln -s /opt/powershell/pwsh /usr/bin/pwsh && \
    # install module outsize of powershell due to segfaults on emulated arm
    curl -L -o powershell-yaml.nupkg https://www.powershellgallery.com/api/v2/package/powershell-yaml/0.4.10  && \
    mkdir -p $HOME/.local/share/powershell/Modules/powershell-yaml/0.4.10 && \
    unzip powershell-yaml.nupkg -x */.rels *.nuspec *.xml -d $HOME/.local/share/powershell/Modules/powershell-yaml/0.4.10 && \
    rm powershell-yaml.nupkg && \
    apt-get clean

# Minimalized Google cloud sdk
FROM base AS gcloud-installer

ENV GCLOUD_PATH=/opt/google-cloud-sdk
ENV PATH=$GCLOUD_PATH/bin:$PATH
ENV CLOUDSDK_PYTHON=/usr/bin/python3
# Download and install cloud sdk. Review the components I install, you may not need them.
RUN GCLOUDCLI_URL="https://dl.google.com/dl/cloudsdk/channels/rapid/downloads/google-cloud-cli-linux-x86_64.tar.gz" && \
if [ "${TARGETARCH}" = "arm64" ]; then \
  GCLOUDCLI_URL="https://dl.google.com/dl/cloudsdk/channels/rapid/downloads/google-cloud-cli-linux-arm.tar.gz"; \
fi && \
    curl $GCLOUDCLI_URL -o gcloud.tar.gz && \
    tar xzf gcloud.tar.gz -C /opt && \
    rm gcloud.tar.gz && \
    rm -rf $GCLOUD_PATH/platform/bundledpythonunix && \
    gcloud config set core/disable_usage_reporting true && \
    gcloud config set component_manager/disable_update_check true && \
    gcloud config set metrics/environment github_docker_image && \
    gcloud components remove -q bq && \
    gcloud components install -q beta kubectl-oidc gke-gcloud-auth-plugin && \
    rm -rf $(find $GCLOUD_PATH/ -regex ".*/__pycache__") && \
    rm -rf $GCLOUD_PATH/.install/.backup && \
    rm -rf $GCLOUD_PATH/bin/anthoscli && \
    gcloud --version


FROM base AS final

# Install all locales
RUN locale-gen en_US.UTF-8
RUN update-locale LANG=en_US.UTF-8

RUN apt-get install -y locales locales-all

ENV PATH=/opt/google-cloud-sdk/bin:$PATH
ENV CLOUDSDK_PYTHON=/usr/bin/python3
COPY --from=gcloud-installer /opt/google-cloud-sdk /opt/google-cloud-sdk
# This is to be able to update gcloud packages
RUN git config --system credential.'https://source.developers.google.com'.helper gcloud.sh

# Azure CLI
RUN apt-get update && apt-get install -y --no-install-recommends apt-transport-https ca-certificates curl gnupg lsb-release && \
  mkdir -p /etc/apt/keyrings && \
  curl -sLSk https://packages.microsoft.com/keys/microsoft.asc | gpg --dearmor | tee /etc/apt/keyrings/microsoft.gpg > /dev/null && \
  chmod go+r /etc/apt/keyrings/microsoft.gpg

# Microsoft does not publish an azure-cli suite for every Ubuntu release (lsb_release -cs returns an unpublished codename on 26.10), so pin the newest published suite
ARG AZ_DIST=noble
RUN echo "Types: deb" > /etc/apt/sources.list.d/azure-cli.sources && \
  echo "URIs: https://packages.microsoft.com/repos/azure-cli/" >> /etc/apt/sources.list.d/azure-cli.sources && \
  echo "Suites: ${AZ_DIST}" >> /etc/apt/sources.list.d/azure-cli.sources && \
  echo "Components: main" >> /etc/apt/sources.list.d/azure-cli.sources && \
  echo "Architectures: $(dpkg --print-architecture)" >> /etc/apt/sources.list.d/azure-cli.sources && \
  echo "Signed-by: /etc/apt/keyrings/microsoft.gpg" >> /etc/apt/sources.list.d/azure-cli.sources && \
  apt-get update && apt-get install -y --no-install-recommends azure-cli && \
  # Include the installed Azure CLI core so pip resolves upgrades within its dependency constraints.
  azure_cli_core=$(/opt/az/bin/python3 -m pip list --format=json | jq -er '.[] | select(.name == "azure-cli-core") | .version') && \
  /opt/az/bin/python3 -m pip install --no-cache-dir --root-user-action=ignore --upgrade \
    "azure-cli-core==${azure_cli_core}" pip urllib3 cryptography pyopenssl oauthlib && \
  /opt/az/bin/python3 -m pip check

# AWS CLI
RUN AWSCLI_URL="https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" && \
  if [ "${TARGETARCH}" = "arm64" ]; then \
    AWSCLI_URL="https://awscli.amazonaws.com/awscli-exe-linux-aarch64.zip"; \
  fi && \
  curl "${AWSCLI_URL}" -o "awscliv2.zip" && \
  unzip -q awscliv2.zip && ./aws/install -i /opt/aws -b /usr/bin/ && \
  rm awscliv2.zip && \
  rm -rf ./aws && \
  aws --version
