import java.sql.*;

/** 68_Derby_2 client (DERBY-3883). Run as `java -cp derbyclient.jar ClobUpd.java init|upd` (single-file source launch).
 *  init: creates table c with one 20000-char Clob row (database lobdb, create=true).
 *  upd : one network-client session: getClob of the row, setString(1, 30000 chars) twice, commit. The second setString runs LOBStreamControl.replaceBytes with an old temp
 *        file and a block that ends at the last byte (endPos == length), so the old temp LOBFile stays open on the server. */
public class ClobUpd {
    public static void main(String[] a) throws Exception {
        Class.forName("org.apache.derby.jdbc.ClientDriver");
        if (a[0].equals("init")) {
            try (Connection c = DriverManager.getConnection("jdbc:derby://localhost:1527/lobdb;create=true")) {
                Statement s = c.createStatement();
                s.executeUpdate("create table c (id int, c clob(1M))");
                PreparedStatement p = c.prepareStatement("insert into c values (1, ?)");
                StringBuilder b = new StringBuilder();
                for (int i = 0; i < 20000; i++) b.append((char) ('a' + i % 26));
                p.setString(1, b.toString());
                p.executeUpdate();
            }
            System.out.println("init ok");
            return;
        }
        try (Connection c = DriverManager.getConnection("jdbc:derby://localhost:1527/lobdb")) {
            c.setAutoCommit(false);
            ResultSet rs = c.createStatement().executeQuery("select c from c where id = 1");
            rs.next();
            Clob cl = rs.getClob(1);
            StringBuilder b = new StringBuilder();
            for (int i = 0; i < 30000; i++) b.append((char) ('A' + i % 26));
            String big = b.toString();
            for (int i = 0; i < 20; i++) cl.setString(1, big); // MELT_bench 2026-12-21: 20 calls (user decision: with the aspect loaded, 12 calls stayed under 1024 fds in MELT and in 2 of 4 BASE aj runs). 2026-12-17: 12 calls (was 2; 6 calls gave peak fd 630 at s20), every call after the first leaves one old temp LOB file open (measured: 4 calls 399 fds, 6 calls 449 fds vs 102 for 2 calls over 120 triggers)
            c.commit();
        }
        System.out.println("upd ok");
    }
}
