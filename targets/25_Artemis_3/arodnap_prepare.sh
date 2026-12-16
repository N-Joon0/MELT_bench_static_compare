#!/bin/bash
# Build fix on the COPY of the source tree (cwd /w), see targets/7_Artemis_2/arodnap_prepare.sh. src/<target> is never changed.
# The test-suite modules need test-jars of other modules, which `mvn compile` does not build; the leak file is in artemis-server.
set -eu
sed -i '/<module>tests<\/module>/d; /<module>examples<\/module>/d' pom.xml
