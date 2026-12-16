#!/bin/bash
# Build fix on the COPY only (runs in /w before Arodnap): pin the Gradle distribution that gradle/wrapper downloads (sha256 of gradle-7.4.1-bin.zip, checked on 2026-12-10).
set -eu
echo 'distributionSha256Sum=e5444a57cda4a95f90b0c9446a9e1b47d3d7f69057765bfb54bd4f482542d548' >> gradle/wrapper/gradle-wrapper.properties
