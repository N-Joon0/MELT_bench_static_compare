import java.util.*;
import org.apache.bookkeeper.client.*;

/** 64_BookKeeper normal trigger client (S8 normal search 2026-12-15). Every mode ends with the ledgers DELETED (the bookie garbage collector then closes and removes the index files),
 *  so no fd stays open in the bookie. usage: BkNorm <mode> <ledgers> <entries> <entry bytes>
 *  modes: wd = write entries, close, delete; wrd = write, read all back, close, delete; rec = write, do not close, open the ledger again with recovery (fences it), read, delete;
 *         async = asyncAddEntry, wait, close, delete; empty = create, close, delete without any entry. */
public class BkNorm {
  static final byte[] PW = "pw".getBytes();
  public static void main(String[] a) throws Exception {
    String mode = a[0];
    int n = Integer.parseInt(a[1]), ne = Integer.parseInt(a[2]), sz = Integer.parseInt(a[3]);
    BookKeeper bk = new BookKeeper("localhost:2181");
    byte[] data = new byte[sz];
    Arrays.fill(data, (byte) 'x');
    List<Long> ids = new ArrayList<Long>();
    long read = 0;
    for (int i = 0; i < n; i++) {
      LedgerHandle lh = bk.createLedger(1, 1, BookKeeper.DigestType.CRC32, PW);
      ids.add(lh.getId());
      if (mode.equals("async")) {
        final java.util.concurrent.CountDownLatch cl = new java.util.concurrent.CountDownLatch(ne);
        for (int j = 0; j < ne; j++) {
          lh.asyncAddEntry(data, new AsyncCallback.AddCallback() {
            public void addComplete(int rc, LedgerHandle l, long e, Object ctx) { if (rc == 0) cl.countDown(); }
          }, null);
        }
        if (!cl.await(30, java.util.concurrent.TimeUnit.SECONDS)) throw new RuntimeException("async add timeout");
      } else {
        for (int j = 0; j < ne; j++) lh.addEntry(data);
      }
      if (mode.equals("rec")) {
        LedgerHandle rh = bk.openLedger(lh.getId(), BookKeeper.DigestType.CRC32, PW);
        if (ne > 0) { Enumeration<LedgerEntry> en = rh.readEntries(0, rh.getLastAddConfirmed()); while (en.hasMoreElements()) read += en.nextElement().getLength(); }
        rh.close();
      } else if (mode.equals("wrd")) {
        if (ne > 0) { Enumeration<LedgerEntry> en = lh.readEntries(0, ne - 1); while (en.hasMoreElements()) read += en.nextElement().getLength(); }
      }
      try { lh.close(); } catch (BKException e) { if (!mode.equals("rec")) throw e; }
    }
    for (long id : ids) bk.deleteLedger(id);
    bk.close();
    System.out.println("normal done mode=" + mode + " ledgers=" + n + " entries=" + ne + " read=" + read);
  }
}
