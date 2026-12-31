import org.apache.hadoop.conf.Configuration;
import org.apache.hadoop.hbase.HBaseConfiguration;
import org.apache.hadoop.hbase.TableName;
import org.apache.hadoop.hbase.client.Admin;
import org.apache.hadoop.hbase.client.ColumnFamilyDescriptorBuilder;
import org.apache.hadoop.hbase.client.Connection;
import org.apache.hadoop.hbase.client.ConnectionFactory;
import org.apache.hadoop.hbase.client.Put;
import org.apache.hadoop.hbase.client.Table;
import org.apache.hadoop.hbase.client.TableDescriptorBuilder;
import org.apache.hadoop.hbase.util.Bytes;

/** Leak trigger of HBASE-25287 (HBase 2.4.0): create table, put one row, flush. The flush makes the RegionServer open a new HFile reader (HStore.createStoreFileAndReader ->
 *  HFile.createReader -> HFileInfo.initMetaAndIndex), whose stream is not unbuffered: its connection to the DataNode stays open. Trigger of the survey (trigger.rb), through the client API.
 *  Every trigger has its own table (session id + sequence), so concurrent sessions never share a table. The client finds ZooKeeper through the container alias (the server uses it as host name).
 *  Driver args: none. */
public class HBaseTableDriver implements Driver {
    String host, prefix;
    Configuration conf;
    Connection cn;
    long seq;
    long arr;

    public void init(String h, int p, String[] a) throws Exception {
        host = h;
        conf = HBaseConfiguration.create();
        conf.set("hbase.zookeeper.quorum", h);
        conf.setInt("hbase.client.retries.number", 4);
        conf.setInt("hbase.rpc.timeout", 30000);
        conf.setInt("hbase.client.operation.timeout", 60000);
        conf.setInt("zookeeper.session.timeout", 60000);
        prefix = "t" + Long.toHexString(System.nanoTime()) + "x" + ProcessHandle.current().pid() + "_";
        cn = ConnectionFactory.createConnection(conf);
    }

    /** A connection that broke (RM closed a socket of the client connection, server restart) fails this trigger; the next trigger opens a new connection. */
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
        if (cn == null) cn = ConnectionFactory.createConnection(conf);
        TableName tn = TableName.valueOf(prefix + (++seq));
        arr = System.currentTimeMillis() * 1000000L;
        try (Admin ad = cn.getAdmin()) {
            ad.createTable(TableDescriptorBuilder.newBuilder(tn).setColumnFamily(ColumnFamilyDescriptorBuilder.of("f")).build());
            try (Table t = cn.getTable(tn)) {
                t.put(new Put(Bytes.toBytes("r1")).addColumn(Bytes.toBytes("f"), Bytes.toBytes("c"), Bytes.toBytes("v")));
            }
            ad.flush(tn);
        }
        return tn.getNameAsString();
    }

    public long arrivalNs() { return arr; }

    public void close() {
        try { if (cn != null) cn.close(); } catch (Throwable t) { }
    }
}
