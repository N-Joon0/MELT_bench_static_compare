import org.apache.hadoop.conf.Configuration;
import org.apache.hadoop.hbase.*;
import org.apache.hadoop.hbase.client.*;
import org.apache.hadoop.hbase.util.Bytes;
import java.util.*;

// usage: java Cli94.java create [table] | load <n> [tag] [table] | setup <table> | regions | cycle | reopen   (table defaults to t1)
//  create: table family f; load n: put n rows and flush; setup: create the table if missing, then three loads of 200 rows with a flush each
//  (three store files; used for the per-session tables t1..t20); reopen: force unassign + assign of the first region of t1
public class Cli94 {
  static void load(Configuration c, HBaseAdmin ad, String tn, int n, String tag) throws Exception {
    HTable h = new HTable(c, tn);
    byte[] v = new byte[1024]; Arrays.fill(v, (byte) 'x');
    for (int i = 0; i < n; i++) { Put p = new Put(Bytes.toBytes(tag + i)); p.add(Bytes.toBytes("f"), Bytes.toBytes("q"), v); h.put(p); }
    h.flushCommits(); h.close();
    ad.flush(tn);
  }
  public static void main(String[] a) throws Exception {
    Configuration c = HBaseConfiguration.create();
    HBaseAdmin ad = new HBaseAdmin(c);
    byte[] t = Bytes.toBytes("t1");
    switch (a[0]) {
      case "create": {
        HTableDescriptor d = new HTableDescriptor(a.length > 1 ? a[1] : "t1");
        d.addFamily(new HColumnDescriptor("f"));
        ad.createTable(d);
        break;
      }
      case "load": {
        load(c, ad, a.length > 3 ? a[3] : "t1", Integer.parseInt(a[1]), a.length > 2 ? a[2] : "r");
        break;
      }
      case "setup": {
        String tn = a[1];
        if (!ad.tableExists(tn)) {
          HTableDescriptor d = new HTableDescriptor(tn);
          d.addFamily(new HColumnDescriptor("f"));
          ad.createTable(d);
        }
        for (String tag : new String[] {"a", "b", "c"}) load(c, ad, tn, 200, tag);
        break;
      }
      case "regions": {
        for (HRegionInfo r : ad.getTableRegions(t)) System.out.println(r.getRegionNameAsString() + " " + r.getEncodedName());
        break;
      }
      case "cycle": {
        // disable the table (closes the region), then enable it asynchronously (region open runs Store.loadStoreFiles)
        try { ad.disableTable("t1"); } catch (Exception e) { System.out.println("disable: " + e); }
        try { ad.enableTableAsync(t); } catch (Exception e) { System.out.println("enable: " + e); }
        break;
      }
      case "reopen": {
        HRegionInfo r = ad.getTableRegions(t).get(0);
        byte[] rn = r.getRegionName();
        try { ad.unassign(rn, true); } catch (Exception e) { System.out.println("unassign: " + e); }
        Thread.sleep(500);
        try { ad.assign(rn); } catch (Exception e) { System.out.println("assign: " + e); }
        break;
      }
    }
  }
}
