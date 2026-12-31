import java.util.concurrent.atomic.AtomicLong;

import org.apache.logging.log4j.LogManager;
import org.apache.logging.log4j.core.LogEvent;
import org.apache.logging.log4j.core.LoggerContext;
import org.apache.logging.log4j.core.appender.AbstractAppender;
import org.apache.logging.log4j.core.config.Configuration;
import org.apache.logging.log4j.core.config.LoggerConfig;
import org.apache.logging.log4j.core.config.Property;

import org.apache.geode.cache.InterestResultPolicy;
import org.apache.geode.cache.NoSubscriptionServersAvailableException;
import org.apache.geode.cache.Region;
import org.apache.geode.cache.client.ClientCache;
import org.apache.geode.cache.client.ClientCacheFactory;
import org.apache.geode.cache.client.ClientRegionShortcut;
import org.apache.geode.cache.client.Pool;
import org.apache.geode.cache.client.PoolManager;
import org.apache.geode.cache.client.internal.PoolImpl;
import org.apache.geode.distributed.internal.ServerLocation;
import org.apache.geode.internal.cache.tier.sockets.ClientProxyMembershipID;

/** Leak trigger of GEODE-9819 (Geode 1.14.3): a durable client registers its subscription queue with a durable-client-id that a RUNNING durable client already holds. The server
 *  (CacheClientNotifier.registerClientInternal) refuses it with "Duplicate durable clients are not allowed" (REPLY_EXCEPTION_DUPLICATE_DURABLE_CLIENT) and keeps the accepted
 *  server-to-client socket open.
 *  The survey ran one holder client JVM (DurClient.java: durable-client-id dupid, subscription enabled, interest in r1, readyForEvents) and one new client JVM with the same id per
 *  trigger. Here both live in the one sidecar JVM of the session, which sends the same handshakes:
 *  init  = the holder: ClientCache with a durable-client-id unique to this sidecar, default pool to host:port with subscription enabled (redundancy 0), region r1 (PROXY), durable
 *          interest in all keys, readyForEvents (as DurClient.java).
 *  send  = one more pool of the same durable client (same durable id, proxy uniqueId reset to 1 like a new client JVM, see send) with subscription enabled: creating it makes the client open a subscription queue on the server (client-to-server connection
 *          + CacheClientUpdater socket) with the same durable id; the server refuses it, the pool has no primary queue (NoSubscriptionServersAvailableException) and is destroyed
 *          at once (its recovery timer would otherwise retry every ping interval and leak more). A trigger whose pool DOES get a primary queue (holder gone) fails, and so does a
 *          trigger without the server's duplicate refusal (the client logs the server's reply "... Duplicate durable clients are not allowed." as a warning: a log4j appender of
 *          this JVM counts it), e.g. a connect that failed because the server could not accept.
 *  Explicit server (addPoolServer / addServer), no locator lookup: the server port of the container alias is reached directly.
 *  Driver args: none. */
public class DupDurableDriver implements Driver {
    String host;
    int port;
    ClientCache cache;
    String durableId;
    long seq;
    long arr;
    static final AtomicLong refusals = new AtomicLong();
    static final String MARK = "Duplicate durable clients are not allowed";

    /** Counts the client's own warning with the server's duplicate refusal (CacheClientUpdater: ServerRefusedConnectionException). */
    static void hookLog() {
        LoggerContext ctx = (LoggerContext) LogManager.getContext(false);
        Configuration cfg = ctx.getConfiguration();
        AbstractAppender ap = new AbstractAppender("melt40dup", null, null, true, Property.EMPTY_ARRAY) {
            public void append(LogEvent e) {
                String m = e.getMessage() == null ? null : e.getMessage().getFormattedMessage();
                if (m != null && m.contains(MARK)) refusals.incrementAndGet();
            }
        };
        ap.start();
        cfg.addAppender(ap);
        for (LoggerConfig lc : cfg.getLoggers().values()) lc.addAppender(ap, null, null);
        cfg.getRootLogger().addAppender(ap, null, null);
        ctx.updateLoggers();
    }

    public void init(String h, int p, String[] a) throws Exception {
        host = h;
        port = p;
        durableId = "melt40_" + ProcessHandle.current().pid() + "_" + Long.toHexString(System.nanoTime());
        cache = new ClientCacheFactory()
            .set("durable-client-id", durableId)
            .set("durable-client-timeout", "600")
            .set("log-level", "warning")
            .addPoolServer(h, p)
            .setPoolSubscriptionEnabled(true)
            .setPoolSubscriptionRedundancy(0)
            .create();
        Region<String, String> r = cache.<String, String>createClientRegionFactory(ClientRegionShortcut.PROXY).create("r1");
        r.registerInterestForAllKeys(InterestResultPolicy.NONE, true);
        cache.readyForEvents();
        hookLog();
        PoolImpl def = (PoolImpl) PoolManager.find(r);
        if (def.getPrimary() == null) throw new IllegalStateException("holder has no primary subscription queue");
    }

    public String send(String unique) throws Exception {
        String name = "dup" + (++seq);
        // A client JVM numbers its pools (ClientProxyMembershipID uniqueId 1, 2, ...) and the server keys proxies by (durable id, uniqueId): a second pool of the same JVM is a
        // different durable session, not a duplicate. A new client JVM starts at 1 like the holder; resetUniqueIdCounter (the API Geode uses for a durable client that restarts
        // its cache) gives this pool uniqueId 1 again, i.e. the same proxy id a new client JVM with this durable id sends.
        ClientProxyMembershipID.resetUniqueIdCounter();
        long before = refusals.get();
        arr = System.currentTimeMillis() * 1000000L;
        Pool pl = PoolManager.createFactory()
            .addServer(host, port)
            .setSubscriptionEnabled(true)
            .setSubscriptionRedundancy(0)
            .setMinConnections(0)
            .create(name);
        try {
            ServerLocation prim = ((PoolImpl) pl).getPrimary();
            throw new IllegalStateException("duplicate durable client was NOT refused: primary queue on " + prim);
        } catch (NoSubscriptionServersAvailableException expected) {
            if (refusals.get() == before) throw new IllegalStateException("no primary queue but no duplicate refusal from the server: " + expected.getMessage());
            return "refused " + name;
        } finally {
            pl.destroy();
        }
    }

    public long arrivalNs() { return arr; }

    public void close() {
        try { if (cache != null) cache.close(false); } catch (Throwable t) { }
    }
}
