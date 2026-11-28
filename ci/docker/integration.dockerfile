# Licensed to the Apache Software Foundation (ASF) under one
# or more contributor license agreements.  See the NOTICE file
# distributed with this work for additional information
# regarding copyright ownership.  The ASF licenses this file
# to you under the Apache License, Version 2.0 (the
# "License"); you may not use this file except in compliance
# with the License.  You may obtain a copy of the License at
#
#   http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing,
# software distributed under the License is distributed on an
# "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
# KIND, either express or implied.  See the License for the
# specific language governing permissions and limitations
# under the License.

FROM docker.io/apache/arrow-dev:amd64-conda-integration@sha256:a153e3b97af6897cfdc623815fbeee47e448c19855806334f40dab75b56e8641

ENV ARROW_USE_CCACHE=OFF \
    ARROW_CPP_EXE_PATH=/build/cpp/debug \
    BUILD_DOCS_CPP=OFF \
    ARROW_INTEGRATION_CPP=ON \
    ARROW_INTEGRATION_CSHARP=OFF \
    ARROW_INTEGRATION_GO=OFF \
    ARROW_INTEGRATION_JAVA=OFF \
    ARROW_INTEGRATION_JS=OFF \
    ARCHERY_INTEGRATION_WITH_NANOARROW="0" \
    ARCHERY_INTEGRATION_WITH_RUST="0"

ENV ARROW_USE_CCACHE=OFF
ENV ARROW_CPP_EXE_PATH=/build/cpp/debug
ENV BUILD_DOCS_CPP=OFF

RUN apt update

RUN apt install build-essential git gcc -y

RUN ln -sf "$(command -v gcc)" /opt/conda/bin/x86_64-conda-linux-gnu-cc
RUN ln -sf "$(command -v g++)" /opt/conda/bin/x86_64-conda-linux-gnu-c++

# Clone the arrow monorepo // TODO: change to the official repo
RUN git clone --depth 1 --branch archery_supports_external_libraries https://github.com/Alex-PLACET/arrow.git /arrow-integration --recurse-submodules

# Build all the integrations
RUN conda run --no-capture-output \
    /arrow-integration/ci/scripts/integration_arrow_build.sh \
    /arrow-integration \
    /build

# Nim toolchain for building the saezh shared library inside the image, so the
# resulting .so matches the container's glibc.
RUN curl -sSfL https://nim-lang.org/download/nim-2.4.2-linux_x64.tar.xz \
    | tar -xJ -C /opt && ln -sf /opt/nim-2.4.2/bin/* /usr/local/bin/

# The Alex-PLACET archery fork calls a cffi symbol the external-library tester
# never declares; map it to the saezh entry point (no-op once fixed upstream).
RUN sed -i 's/self\.dll\.BytesAllocated()/self.dll.external_BytesAllocated()/' \
    /arrow-integration/dev/archery/archery/integration/tester_external_library.py
