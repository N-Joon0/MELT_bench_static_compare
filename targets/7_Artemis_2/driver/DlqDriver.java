import javax.jms.BytesMessage;
import javax.jms.Connection;
import javax.jms.ConnectionFactory;
import javax.jms.Message;
import javax.jms.MessageConsumer;
import javax.jms.MessageProducer;
import javax.jms.Queue;
import javax.jms.Session;
import org.apache.activemq.artemis.jms.client.ActiveMQConnectionFactory;

/** Leak trigger of ARTEMIS-739 (Artemis 1.4.0): LargeServerMessageImpl.copy(newID) opens the copy's file and never closes it; copy() runs when a large message is moved to the dead-letter address.
 *  One trigger = send one large BytesMessage (spec args: size in bytes, default 204800) to a queue of this session, then receive it in a transacted session and roll back
 *  `rollbacks` times (default 10 = the broker's default max-delivery-attempts), which makes the broker move the message to the DLQ. The connection lives as long as the session
 *  (one JMS connection per session thread, like a client application). arrivalNs = the time of the last rollback, when the broker is told to move the message.
 *  Driver args: [size] [rollbacks] [user] [password] */
public class DlqDriver implements Driver {
    Connection conn;
    Session prodSession, consSession;
    MessageProducer producer;
    MessageConsumer consumer;
    byte[] body;
    int rollbacks;
    long arr;

    String host, user, pass;
    int port;

    public void init(String h, int p, String[] a) throws Exception {
        host = h;
        port = p;
        int size = a.length > 0 ? Integer.parseInt(a[0]) : 200 * 1024;
        rollbacks = a.length > 1 ? Integer.parseInt(a[1]) : 10;
        user = a.length > 2 ? a[2] : "admin";
        pass = a.length > 3 ? a[3] : "admin";
        body = new byte[size];
        connect();
    }

    void connect() throws Exception {
        ConnectionFactory cf = new ActiveMQConnectionFactory("tcp://" + host + ":" + port);
        conn = cf.createConnection(user, pass);
        conn.start();
        String qn = "q_" + Long.toHexString(System.nanoTime()) + "_" + ProcessHandle.current().pid();
        prodSession = conn.createSession(true, Session.SESSION_TRANSACTED);
        consSession = conn.createSession(true, Session.SESSION_TRANSACTED);
        Queue q = prodSession.createQueue(qn);
        producer = prodSession.createProducer(q);
        consumer = consSession.createConsumer(consSession.createQueue(qn));
    }

    /** A connection that the server side closed (RM reclaimed the accepted socket, or the broker died) fails this trigger; like an application the client then opens
     *  a new connection (new queue) for the next trigger. */
    public String send(String unique) throws Exception {
        try {
            return sendOnce(unique);
        } catch (Exception e) {
            close();
            try { connect(); } catch (Exception e2) { conn = null; }
            throw e;
        }
    }

    String sendOnce(String unique) throws Exception {
        if (conn == null) connect();
        BytesMessage m = prodSession.createBytesMessage();
        m.writeBytes(body);
        m.setStringProperty("u", unique);
        producer.send(m);
        prodSession.commit();
        for (int i = 0; i < rollbacks; i++) {
            Message r = consumer.receive(10000);
            if (r == null) throw new IllegalStateException("no delivery " + (i + 1) + " of " + rollbacks);
            consSession.rollback();
        }
        arr = System.currentTimeMillis() * 1000000L;
        return "moved";
    }

    public long arrivalNs() { return arr; }

    public void close() {
        try { conn.close(); } catch (Throwable t) { }
    }
}
