#!/bin/bash
# Build fixes on the COPY of the source tree (cwd /w) so that Artemis 1.4.0 (a JDK 8 project, 2016) compiles with JDK 17, which Arodnap needs.
# src/<target> is never changed; these edits are not part of the patch Arodnap produces.
set -eu
# 1. pom hardcodes Error Prone flags (-Xep:...) that plain javac rejects; the old jboss-logging annotation processor crashes on JDK 11+ -> no annotation processing
sed -i 's#<arg>-Xep:NonAtomicVolatileUpdate:ERROR</arg>#<arg>-proc:none</arg>#; /<arg>-Xep:/d' pom.xml
# 2. javax.xml.bind (JAXB) was removed from the JDK in 11: artemis-dto needs it as a dependency
sed -i '0,/<dependencies>/s#<dependencies>#<dependencies><dependency><groupId>javax.xml.bind</groupId><artifactId>jaxb-api</artifactId><version>2.3.1</version></dependency>#' artemis-dto/pom.xml
# 3. the test suite modules (tests/, examples/) need test-jars of other modules and are not needed for the leak file
sed -i '/<module>tests<\/module>/d; /<module>examples<\/module>/d' pom.xml
