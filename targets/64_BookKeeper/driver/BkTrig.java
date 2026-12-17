import java.util.*;
import org.apache.bookkeeper.client.*;

/** 64_BookKeeper trigger (BOOKKEEPER-554): one trigger = create N ledgers with one entry each; the bookie's next flush covers all of them (dirty ledgers) and, because the /dev/shm ledger
 *  directory is full, runs the index relocation loop of LedgerCacheImpl.flushLedger (4.2.0), which never releases the FileInfo of a dirty ledger. usage: BkTrig <ledgers> <hold ms> */
public class BkTrig {
  public static void main(String[] a) throws Exception {
    int n = Integer.parseInt(a[0]);
    BookKeeper bk = new BookKeeper("localhost:2181");
    List<LedgerHandle> hs = new ArrayList<LedgerHandle>();
    for (int i = 0; i < n; i++) {
      LedgerHandle lh = bk.createLedger(1, 1, BookKeeper.DigestType.CRC32, "pw".getBytes());
      lh.addEntry(("entry-" + i).getBytes());
      hs.add(lh);
    }
    Thread.sleep(Long.parseLong(a[1]));
    for (LedgerHandle lh : hs) lh.close();
    bk.close();
    System.out.println("trigger done ledgers=" + n);
  }
}
