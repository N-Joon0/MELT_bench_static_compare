import org.apache.hadoop.conf.Configuration;
import org.apache.hadoop.hbase.HBaseConfiguration;
import org.apache.hadoop.hbase.TableName;
import org.apache.hadoop.hbase.client.Admin;
import org.apache.hadoop.hbase.client.ColumnFamilyDescriptorBuilder;
import org.apache.hadoop.hbase.client.CompactionState;
import org.apache.hadoop.hbase.client.Connection;
import org.apache.hadoop.hbase.client.ConnectionFactory;
import org.apache.hadoop.hbase.client.Get;
import org.apache.hadoop.hbase.client.Put;
import org.apache.hadoop.hbase.client.Table;
import org.apache.hadoop.hbase.client.TableDescriptorBuilder;
import org.apache.hadoop.hbase.util.Bytes;

/** Leak trigger of HBASE-26533 (HBase 2.3.6): StoreScanner.selectScannersFrom skips the file scanners without closing them when InternalScan.checkOnlyMemStore() is set; the test
 *  coprocessor LeakObs (built by fetch.sh) runs such a scan on a Get of row LEAK. One trigger (Trig.java of the survey, "leak i"): put a 2 KB row, flush, Get LEAK, major compaction,
 *  wait until the compaction is over; the compacted-away files stay open. One HBase connection and one table (own name per client JVM) per session.
 *  Driver args: none. The client finds the server through the master RPC port 16000 (host = the container alias, which the server also uses as its host name). */
public class HBaseDriver implements Driver {
    String host;
    Configuration conf;
    Connection cn;
    TableName tn;
    long seq;
    long arr;

    public void init(String h, int p, String[] a) throws Exception {
        host = h;
        conf = HBaseConfiguration.create();
        // the standalone ZooKeeper listens on 127.0.0.1 only (MiniZooKeeperCluster): the client bootstraps through the master (MasterRegistry, HBase 2.3+) instead of ZooKeeper
        conf.set("hbase.client.registry.impl", "org.apache.hadoop.hbase.client.MasterRegistry");
        conf.set("hbase.masters", h + ":16000");
        conf.setInt("hbase.client.retries.number", 4);
        conf.setInt("hbase.rpc.timeout", 30000);
        conf.setInt("hbase.client.operation.timeout", 60000);
        conf.setInt("zookeeper.session.timeout", 60000);
        tn = TableName.valueOf("t_" + Long.toHexString(System.nanoTime()) + "_" + ProcessHandle.current().pid());
        connect();
        try (Admin ad = cn.getAdmin()) {
            ad.createTable(TableDescriptorBuilder.newBuilder(tn).setColumnFamily(ColumnFamilyDescriptorBuilder.of("f")).build());
        }
    }

    void connect() throws Exception {
        cn = ConnectionFactory.createConnection(conf);
    }

    /** A connection that broke (server restarted, RM closed a socket) fails this trigger; the next trigger opens a new connection. */
    public String send(String unique) throws Exception {
        try {
            return sendOnce(unique);
        } catch (Exception e) {
            try { cn.close(); } catch (Throwable t) { }
            cn = null;
            throw e;
        }
    }

    String sendOnce(String unique) throws Exception {
        if (cn == null) connect();
        long i = ++seq;
        byte[] v = new byte[2048];
        java.util.Arrays.fill(v, (byte) 'x');
        try (Table tb = cn.getTable(tn); Admin ad = cn.getAdmin()) {
            tb.put(new Put(Bytes.toBytes("row" + unique + "_" + i)).addColumn(Bytes.toBytes("f"), Bytes.toBytes("q"), v));
            ad.flush(tn);
            arr = System.currentTimeMillis() * 1000000L;
            tb.get(new Get(Bytes.toBytes("LEAK")));
            ad.majorCompact(tn);
            Thread.sleep(1500);
            for (int k = 0; k < 60 && ad.getCompactionState(tn) != CompactionState.NONE; k++) Thread.sleep(500);
        }
        return "compacted";
    }

    public long arrivalNs() { return arr; }

    public void close() {
        try { if (cn != null) cn.close(); } catch (Throwable t) { }
    }
}
