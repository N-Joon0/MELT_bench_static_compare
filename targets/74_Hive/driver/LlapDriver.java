import com.google.protobuf.ByteString;
import java.io.File;
import java.nio.ByteBuffer;
import java.nio.channels.FileChannel;
import java.nio.channels.FileLock;
import java.nio.file.StandardOpenOption;
import org.apache.hadoop.conf.Configuration;
import org.apache.hadoop.hive.llap.daemon.rpc.LlapDaemonProtocolProtos.*;
import org.apache.hadoop.hive.llap.impl.LlapProtocolClientImpl;
import org.apache.hadoop.io.DataOutputBuffer;
import org.apache.hadoop.io.Text;
import org.apache.hadoop.security.Credentials;
import org.apache.hadoop.security.UserGroupInformation;
import org.apache.hadoop.security.token.Token;
import org.apache.tez.common.security.JobTokenIdentifier;
import org.apache.tez.common.security.JobTokenSecretManager;
import org.apache.tez.dag.api.UserPayload;
import org.apache.tez.runtime.library.processor.SleepProcessor;

/** Leak trigger of HIVE-24569 (Hive 3.1.2 LLAP daemon), the survey's own client (LlapTrigger) as a sidecar driver. One trigger = submitWork of a one-fragment Tez vertex
 *  (SleepProcessor, sleeps `sleepMs`), `waitMs` later queryComplete for the same query (what the Tez AM / HiveServer2 sends). queryComplete purges the per-query log appender and
 *  then kills the fragment; the killed fragment thread logs on the same queryId and creates a new per-query appender (an open log file) that nothing purges.
 *  Every query has its own queryId (session id << 14 + sequence): sessions never share a query.
 *  At most SLOTS (8, the daemon's executors) queries are in flight across all session JVMs (2026-12-21): with 20 sessions up to 70 % of the submissions came
 *  back REJECTED, and the driver threw before queryComplete, so the per-query log file of every rejected query stayed open (most of the old EMFILE came from
 *  these, not from the HIVE-24569 path). A send takes the first free slot lock (/tmp/llap_slot_<n>.lock) and holds it until queryComplete is sent; a rejected
 *  query still gets its queryComplete before the trigger fails, so it leaves no file behind.
 *  Driver args: [waitMs (default 3000), sleepMs (default 20000)]. */
public class LlapDriver implements Driver {
    LlapProtocolClientImpl client;
    ByteString credBytes;
    byte[] payload;
    int waitMs, sess, seq;
    long arr;
    static final int SLOTS = 8;

    static FileLock takeSlot() throws Exception {
        while (true) {
            for (int n = 0; n < SLOTS; n++) {
                FileChannel ch = FileChannel.open(new File("/tmp/llap_slot_" + n + ".lock").toPath(), StandardOpenOption.CREATE, StandardOpenOption.WRITE);
                FileLock l = ch.tryLock();
                if (l != null) return l;
                ch.close();
            }
            Thread.sleep(20);
        }
    }

    public void init(String host, int port, String[] a) throws Exception {
        waitMs = a.length > 0 ? Integer.parseInt(a[0]) : 3000;
        int sleepMs = a.length > 1 ? Integer.parseInt(a[1]) : 20000;
        sess = (int) ((System.nanoTime() ^ (ProcessHandle.current().pid() * 7919L)) & 0xffff);
        Configuration conf = new Configuration();
        UserGroupInformation ugi = UserGroupInformation.getCurrentUser();
        client = new LlapProtocolClientImpl(conf, host, port, ugi, null, null);
        Token<JobTokenIdentifier> tok = new Token<JobTokenIdentifier>(new JobTokenIdentifier(new Text("job_x")), new JobTokenSecretManager());
        Credentials cr = new Credentials();
        org.apache.tez.common.security.TokenCache.setSessionToken(tok, cr);
        DataOutputBuffer dob = new DataOutputBuffer();
        cr.writeTokenStorageToStream(dob);
        credBytes = ByteString.copyFrom(dob.getData(), 0, dob.getLength());
        UserPayload up = new SleepProcessor.SleepProcessorConfig(sleepMs).toUserPayload();
        ByteBuffer bb = up.getPayload().duplicate();
        payload = new byte[bb.remaining()];
        bb.get(payload);
    }

    public String send(String unique) throws Exception {
        FileLock slot = takeSlot();
        try {
            return sendInSlot();
        } finally {
            slot.channel().close();
        }
    }

    String sendInSlot() throws Exception {
        int i = (sess << 14) + (++seq);
        QueryIdentifierProto qid = QueryIdentifierProto.newBuilder().setApplicationIdString("application_1700000000000_0001").setDagIndex(i).setAppAttemptNumber(1).build();
        SignableVertexSpec v = SignableVertexSpec.newBuilder().setUser("root").setSignatureKeyId(0).setQueryIdentifier(qid).setHiveQueryId("hive_q" + i).setDagName("dag" + i)
            .setVertexName("Map 1").setVertexIndex(0).setTokenIdentifier("tok")
            .setProcessorDescriptor(EntityDescriptorProto.newBuilder().setClassName("org.apache.tez.runtime.library.processor.SleepProcessor")
                .setUserPayload(UserPayloadProto.newBuilder().setUserPayload(ByteString.copyFrom(payload)).setVersion(0)))
            .setVertexParallelism(1).build();
        SubmitWorkRequestProto req = SubmitWorkRequestProto.newBuilder().setWorkSpec(VertexOrBinary.newBuilder().setVertex(v)).setFragmentNumber(0).setAttemptNumber(0)
            .setContainerIdString("container_1700000000000_0001_01_00000" + (i % 10)).setAmHost("localhost").setAmPort(1).setCredentialsBinary(credBytes).build();
        SubmitWorkResponseProto resp = client.submitWork(null, req);
        if (resp.getSubmissionState() != SubmissionStateProto.ACCEPTED) {
            client.queryComplete(null, QueryCompleteRequestProto.newBuilder().setQueryIdentifier(qid).setDeleteDelay(0).build());
            throw new RuntimeException("submitWork " + resp.getSubmissionState());
        }
        Thread.sleep(waitMs);
        arr = System.currentTimeMillis() * 1000000L;
        client.queryComplete(null, QueryCompleteRequestProto.newBuilder().setQueryIdentifier(qid).setDeleteDelay(0).build());
        return "q" + i;
    }

    public long arrivalNs() { return arr; }
}
