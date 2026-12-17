import org.apache.hadoop.conf.Configuration;
import org.apache.hadoop.hbase.*;
import org.apache.hadoop.hbase.client.*;
import org.apache.hadoop.hbase.util.Bytes;
import java.io.*;
import java.nio.channels.*;
import java.util.*;

// 83_HBase_7 normal triggers (S8 search 2026-12-15). Single-file launcher run inside the target container:
//   java -cp "/work/conf:/work/hbase-0.94.3/hbase-0.94.3.jar:/work/hbase-0.94.3/lib/*" NormalOps94.java <kind> <unique>
// None of the kinds touches table t1 or its store files (the leak trigger Trig94 disables t1 and corrupts one of its store files; a normal trigger on t1 would collide with it).
// Own table nrm_fixed (family f, three store files, created on first use under a file lock: same shape as t1, but never corrupted):
//   fixed_reopen   unassign + assign of the region of nrm_fixed (the region open runs Store.loadStoreFiles on 3 healthy store files), wait until a Get is answered
//   fixed_cycle    disable + enable nrm_fixed (close and open of the region), wait until a Get is answered
// Throw-away tables nrm_<unique>:
//   table_cycle    create, disable, delete (empty table)
//   table_data     create, put one row, flush (store file written), disable, delete
public class NormalOps94 {
  static final byte[] F = Bytes.toBytes("f");
  static void setupFixed(Configuration c, HBaseAdmin ad) throws Exception {
    new File("/work/tmp").mkdirs();
    try (RandomAccessFile raf = new RandomAccessFile("/work/tmp/nrm_state.lock", "rw"); FileLock lk = raf.getChannel().lock()) {
      if (ad.tableExists("nrm_fixed")) return;
      HTableDescriptor d = new HTableDescriptor("nrm_fixed");
      d.addFamily(new HColumnDescriptor("f"));
      ad.createTable(d);
      byte[] v = new byte[1024]; Arrays.fill(v, (byte) 'y');
      HTable h = new HTable(c, "nrm_fixed");
      for (String tag : new String[] {"a", "b", "c"}) {
        for (int i = 0; i < 50; i++) { Put p = new Put(Bytes.toBytes(tag + i)); p.add(F, Bytes.toBytes("q"), v); h.put(p); }
        h.flushCommits();
        ad.flush("nrm_fixed");
      }
      h.close();
    }
  }
  static void waitServed(Configuration c, String table) throws Exception {
    HTable h = new HTable(c, table);
    try { h.get(new Get(Bytes.toBytes("a0"))); } finally { h.close(); }
  }
  public static void main(String[] a) throws Exception {
    String kind = a[0];
    String u = a.length > 1 ? a[1] : Long.toString(System.nanoTime());
    Configuration c = HBaseConfiguration.create();
    HBaseAdmin ad = new HBaseAdmin(c);
    switch (kind) {
      case "fixed_reopen": {
        setupFixed(c, ad);
        HRegionInfo r = ad.getTableRegions(Bytes.toBytes("nrm_fixed")).get(0);
        byte[] rn = r.getRegionName();
        ad.unassign(rn, true);
        Thread.sleep(300);
        try { ad.assign(rn); } catch (Exception e) { System.out.println("assign: " + e); }
        waitServed(c, "nrm_fixed");
        break;
      }
      case "fixed_cycle": {
        setupFixed(c, ad);
        ad.disableTable("nrm_fixed");
        ad.enableTable("nrm_fixed");
        waitServed(c, "nrm_fixed");
        break;
      }
      case "table_cycle":
      case "table_data": {
        String t = "nrm_" + u;
        HTableDescriptor d = new HTableDescriptor(t);
        d.addFamily(new HColumnDescriptor("f"));
        ad.createTable(d);
        if (kind.equals("table_data")) {
          HTable h = new HTable(c, t);
          Put p = new Put(Bytes.toBytes("r" + u)); p.add(F, Bytes.toBytes("q"), Bytes.toBytes("v" + u));
          h.put(p); h.flushCommits(); h.close();
          ad.flush(t);
        }
        ad.disableTable(t);
        ad.deleteTable(t);
        break;
      }
      default:
        System.err.println("unknown kind " + kind);
        System.exit(2);
    }
    System.out.println("ok " + kind + " " + u);
  }
}
