// 38_HBase_2 normal triggers (S8 search 2026-12-15), single-file launcher run inside the target container:
//   java -cp "/work/confB:<hbase classpath>" NormalOps.java <kind> <unique>
// All kinds work on cluster B (conf /work/confB: it has no replication peer, so the replication source of cluster A that the leak trigger PutOne.java drives is not involved) and
// use files (WAL, region directories, snapshot manifests) that are opened and closed again.
//   table_cycle     create table nrm_<unique> (family cf), disable it, delete it                       (region directory, .regioninfo, WAL appends)
//   table_data      same, with one put in between (the disable flushes the memstore: store file written, read, closed with the region)
//   roll_wal        Admin.rollWALWriter on the region server of B (old WAL closed, new WAL opened)
//   snapshot_skip   snapshot of t1 of B with SKIPFLUSH (no store file is created), then delete the snapshot (manifest files in .hbase-snapshot)
import java.util.*;
import org.apache.hadoop.conf.Configuration;
import org.apache.hadoop.hbase.*;
import org.apache.hadoop.hbase.client.*;
import org.apache.hadoop.hbase.util.Bytes;

public class NormalOps {
  public static void main(String[] a) throws Exception {
    String kind = a[0];
    String u = a.length > 1 ? a[1] : Long.toString(System.nanoTime());
    Configuration conf = HBaseConfiguration.create();
    try (Connection c = ConnectionFactory.createConnection(conf); Admin ad = c.getAdmin()) {
      switch (kind) {
        case "table_cycle":
        case "table_data": {
          TableName tn = TableName.valueOf("nrm_" + u);
          ad.createTable(TableDescriptorBuilder.newBuilder(tn).setColumnFamily(ColumnFamilyDescriptorBuilder.of("cf")).build());
          if (kind.equals("table_data")) {
            try (Table t = c.getTable(tn)) {
              Put p = new Put(Bytes.toBytes("r" + u));
              p.addColumn(Bytes.toBytes("cf"), Bytes.toBytes("c"), Bytes.toBytes("v" + u));
              t.put(p);
            }
          }
          ad.disableTable(tn);
          ad.deleteTable(tn);
          System.out.println("ok " + kind + " " + u);
          break;
        }
        case "roll_wal": {
          for (ServerName sn : ad.getRegionServers()) ad.rollWALWriter(sn);
          System.out.println("ok roll_wal " + u);
          break;
        }
        case "snapshot_skip": {
          String sn = "nrm_snap_" + u;
          ad.snapshot(sn, TableName.valueOf("t1"), org.apache.hadoop.hbase.client.SnapshotType.SKIPFLUSH);
          ad.deleteSnapshot(sn);
          System.out.println("ok snapshot_skip " + u);
          break;
        }
        default:
          System.err.println("unknown kind " + kind);
          System.exit(2);
      }
    }
  }
}
