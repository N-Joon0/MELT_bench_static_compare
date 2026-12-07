import java.util.Arrays;
import java.util.List;
import org.apache.iotdb.rpc.IoTDBConnectionException;
import org.apache.iotdb.session.Session;
import org.apache.iotdb.session.SessionDataSet;
import org.apache.iotdb.tsfile.file.metadata.enums.TSDataType;

/** Leak trigger of IOTDB-1574 (IoTDB 0.12.1): a query that reads an UNSEALED TsFile opens an UnClosedTsFileReader (FileReaderManager.get(path, false)); at the end of the query
 *  QueryFileManager.removeUsedFilesForQuery decreases the reference with isClosed=true, so the reader of the file is never closed. Trigger of the survey, through the Session client
 *  instead of the CLI (same statements): insert one point (avg_series_point_number_threshold=1 flushes the memtable into the still unsealed TsFile), wait 2 s, select exactly that
 *  point, then flush (seals the file; the next insert opens a new TsFile). Every cycle leaves the reader of its own TsFile open.
 *  Each session uses its own storage group (root.s<hex>), so concurrent sessions do not share a TsFile and one flush does not seal the file of another session's cycle.
 *  Driver args: [wait_ms] (default 2000). */
public class IotdbDriver implements Driver {
    Session session;
    String host, sg;
    int port, waitMs;
    long seq;
    long arr;

    public void init(String h, int p, String[] a) throws Exception {
        host = h;
        port = p;
        waitMs = a.length > 0 ? Integer.parseInt(a[0]) : 2000;
        sg = "root.s" + Long.toHexString(System.nanoTime()) + "x" + ProcessHandle.current().pid();
        connect();
    }

    void connect() throws Exception {
        session = new Session(host, port, "root", "root");
        session.open(false);
    }

    /** A broken connection (RM closed the accepted socket) fails this trigger; the next trigger opens a new session. */
    public String send(String unique) throws Exception {
        try {
            return sendOnce(unique);
        } catch (Exception e) {
            try { session.close(); } catch (Throwable t) { }
            session = null;
            throw e;
        }
    }

    String sendOnce(String unique) throws Exception {
        if (session == null) connect();
        long i = ++seq;
        long t = 5000 + i * 10;
        List<String> ms = Arrays.asList("s1");
        List<TSDataType> ty = Arrays.asList(TSDataType.INT32);
        session.insertRecord(sg + ".d1", t, ms, ty, (int) i);
        arr = System.currentTimeMillis() * 1000000L;
        Thread.sleep(waitMs);
        SessionDataSet ds = session.executeQueryStatement("select s1 from " + sg + ".d1 where time = " + t);
        int rows = 0;
        while (ds.hasNext()) { ds.next(); rows++; }
        ds.closeOperationHandle();
        session.executeNonQueryStatement("flush " + sg);
        return "rows=" + rows;
    }

    public long arrivalNs() { return arr; }

    public void close() {
        try { if (session != null) session.close(); } catch (Throwable t) { }
    }
}
