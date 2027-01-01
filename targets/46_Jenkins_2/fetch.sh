#!/bin/bash
# Runs after sc.py fetch has copied jenkins.war (Jenkins 2.541.3, war-stable) into /pristine and extracted the MCP Java SDK 2.0.1 source into /src. Port of the MELT_bench fetch.sh, same files and checksums.
# Builds the host server directory /pristine/jenkins: jenkins.war, winstone.jar (from the war; boot.sh starts winstone.Launcher from it) and jhome_template/plugins/*.hpi = the mcp-server plugin
# 0.217 (the target) and its 5 non-optional dependency plugins (update center, sha256). The leak classes are in WEB-INF/lib/mcp-core-2.0.1.jar of mcp-server.hpi (recipe nested_wars).
# SC only: /pristine/compile_libs = compile class path of the swap (recipe compile_classpath_dirs) and of the Arodnap module build, never run: slf4j-api from the war (the plugin gets it from
# the Jenkins core), winstone.jar (jakarta.servlet) and the library jars of the plugins.
set -eu
P=/pristine; D=$P/jenkins; PL=$D/jhome_template/plugins
mkdir -p "$PL" "$P/compile_libs"
plug() {   # id version sha256: cached as extra__<id>-<version>.hpi (the update center calls every file <id>.hpi)
  local c="/cache/extra__$1-$2.hpi"
  if [ ! -f "$c" ]; then curl -fsSL "https://updates.jenkins.io/download/plugins/$1/$2/$1.hpi" -o "$c.part"; mv "$c.part" "$c"; fi
  [ "$(sha256sum "$c" | cut -d' ' -f1)" = "$3" ] || { echo "fetch.sh: sha256 mismatch for $c (kept)" >&2; exit 1; }
  [ -f "$PL/$1.hpi" ] || cp "$c" "$PL/$1.hpi"
  echo "ok $1 $2"
}
plug mcp-server 0.217.va_68c4a_0fc67c c369438d27aa7ff2f527f29ab9d4b0de4df9bd73b94c0c1dada77c258c961108
plug commons-lang3-api 3.20.0-109.ve43756e2d2b_4 aa0908e0002c23c329df1f5e36d2ea9af6dfbd7c7f71fcf413cc471f335c2052
plug jackson3-api 3.2.1-92.vd25c2e23c180 6d716b72fb70f2f399a628aae858b69e8bfd3ecc5f7e052e8e56b394f843cd87
plug jackson-annotations2-api 2.22-19.v10a_a_582ea_26e f13d0a17af6f8c8939a6edd30952006b77dca4760b1f40e0289c363918b7d17d
plug snakeyaml-engine-api 3.0.1-5.vd98ea_ff3b_92e dafc5fa060c9589d7b7e85aa8fc49239ad20841cba855e14a7bf7f064a257b0d
plug woodstox-core-api 7.2.1-6.v3718a_a_11f5c4 443bb0e652901dbcbf1a6ba8e839351997896bdb7b2c16d36bdc16f5fea33c3e
[ -f "$D/jenkins.war" ] || cp "$P/jenkins.war" "$D/jenkins.war"
[ -f "$D/winstone.jar" ] || unzip -p "$D/jenkins.war" executable/winstone.jar > "$D/winstone.jar"
[ -f "$P/compile_libs/winstone.jar" ] || cp "$D/winstone.jar" "$P/compile_libs/winstone.jar"
[ -f "$P/compile_libs/slf4j-api-2.0.17.jar" ] || unzip -p "$D/jenkins.war" WEB-INF/lib/slf4j-api-2.0.17.jar > "$P/compile_libs/slf4j-api-2.0.17.jar"
# the library jars of the six plugins (Reactor, Jackson 3, ...): the Arodnap module build of mcp-core compiles the whole module and sc.py does not open .hpi files
for h in "$PL"/*.hpi; do unzip -q -n -j "$h" 'WEB-INF/lib/*.jar' -d "$P/compile_libs"; done
echo "fetch.sh done"
