#!/usr/bin/env python3
"""31_Accumulo: writes an accumulo-site.xml for the scenario from the shipped example (conf/examples/1GB/standalone/accumulo-site.xml).

  python3 -I /scenario/conf_site.py <shipped accumulo-site.xml> <output accumulo-site.xml> name=value [name=value ...]

Sets (or adds) the given properties; every other property of the example stays as shipped. Used by boot.sh with instance.volumes (all JVMs) and, for the tsK.local tablet
servers only, their own tserver.port.client / replication.receipt.service.port (several tablet servers in one container; the survey used own conf dirs with fixed ports too).
"""
import sys
import xml.etree.ElementTree as ET


def main():
    src, dst = sys.argv[1], sys.argv[2]
    want = dict(a.split("=", 1) for a in sys.argv[3:])
    tree = ET.parse(src)
    root = tree.getroot()
    seen = set()
    for p in root.findall("property"):
        name = p.findtext("name").strip()
        if name in want:
            p.find("value").text = want[name]
            seen.add(name)
    for name, value in want.items():
        if name not in seen:
            p = ET.SubElement(root, "property")
            ET.SubElement(p, "name").text = name
            ET.SubElement(p, "value").text = value
    tree.write(dst, encoding="UTF-8", xml_declaration=True)


if __name__ == "__main__":
    main()
