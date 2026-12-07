import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.io.PrintStream;

/** Long-lived client process of the sidecar_java adapter (scripts/gen/adapters/sidecar_java.py). One process per session.
 *  Usage: java -cp <runner>:<driver build>:<target client jars> SidecarRunner <DriverClass> <host> <port> [driver args...]
 *  stdout: "READY" after Driver.init, or "INITFAIL\t<message>" (exit 1). Then per stdin line "<unique>" one stdout line
 *  "<ok|err>\t<ms>\t<arrival_ns>\t<detail>" (arrival_ns 0 = not reported). End of stdin: Driver.close and exit. */
public class SidecarRunner {
    static String clean(String s) {
        if (s == null) return "";
        s = s.replace('\n', ' ').replace('\r', ' ').replace('\t', ' ');
        return s.length() > 200 ? s.substring(0, 200) : s;
    }

    public static void main(String[] a) throws Exception {
        PrintStream out = System.out;
        System.setOut(System.err);      // the protocol owns stdout: a client library that logs to System.out (log4j console appender) must not write into it
        Driver d;
        try {
            d = (Driver) Class.forName(a[0]).getDeclaredConstructor().newInstance();
            String[] rest = new String[a.length - 3];
            System.arraycopy(a, 3, rest, 0, rest.length);
            d.init(a[1], Integer.parseInt(a[2]), rest);
        } catch (Throwable e) {
            Throwable c = e.getCause() != null ? e.getCause() : e;
            out.println("INITFAIL\t" + clean(c.getClass().getSimpleName() + ": " + c.getMessage()));
            out.flush();
            System.exit(1);
            return;
        }
        out.println("READY");
        out.flush();
        BufferedReader in = new BufferedReader(new InputStreamReader(System.in));
        String line;
        while ((line = in.readLine()) != null) {
            long t0 = System.nanoTime();
            String res = "ok", detail = "";
            try {
                detail = d.send(line.trim());
            } catch (Throwable e) {
                res = "err";
                detail = e.getClass().getSimpleName() + ": " + e.getMessage();
            }
            out.println(res + "\t" + (System.nanoTime() - t0) / 1000000 + "\t" + d.arrivalNs() + "\t" + clean(detail));
            out.flush();
        }
        try { d.close(); } catch (Throwable e) { }
        System.exit(0);
    }
}
