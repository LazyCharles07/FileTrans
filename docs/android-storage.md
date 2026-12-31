# Android storage and upgrades · 0.2.2

**English** | [简体中文](android-storage.zh-CN.md) · [Back to README](../README.md)

Open `dist/FileTrans-test.apk` on your phone or tablet and choose **Update**. Keep the existing app and its data. On the computer, exit the old process and start the new version. Check that both devices show 0.2.2 at the bottom of **Settings**. Older versions cannot restore a connection that resets while you choose a folder.

An in-place update requires the same test signing key. If the signatures differ, keep the existing app installed until you have exported your in-app files. Uninstalling the app can erase them.

## Find received files

The default storage mode is **Automatic**. Review the file list and destination before accepting a transfer. Tap the destination to change it for this transfer. Android creates temporary files after you accept. You have 120 seconds to enter the passcode. Once authenticated, you have 10 minutes to review the list, choose a destination, and retry if necessary. Before receiving a large batch, you can grant folder access in **Settings → Default receive folder**.

| Selection | Where to find the files | Storage use |
| --- | --- | --- |
| Automatic, one regular file | `Download/FileTrans/` in system storage | FileTrans writes one pending file and publishes it after verifying the entire file. |
| Automatic, a folder or multiple items | The folder you choose on the device or SD card the first time, such as `Documents/FileTrans` | FileTrans writes a single file or folder marked `.part` at the destination and renames it on completion. |
| Specific system folder | The selected folder becomes the default for new transfers. | A single item keeps its name. Multiple items go into a separate FileTrans subfolder. Name conflicts get a new name. |
| In-app storage | **My files** in FileTrans | Exporting to another folder creates an additional copy. |

Your device may display a localized name for `Download`. **History** shows the actual name returned by the system. Tap **Open** to launch a system app. If no app can open the file type, browse to the displayed location in the system file manager. Files saved directly to system storage stay there without an extra copy in **My files**.

Direct writes still require space for the files themselves. Allow for filesystem overhead, metadata, cloud provider caches, and any duplicate transfers. Leave temporary items in place during a transfer. They may be visible in a shared folder before the transfer finishes. For private content, consider in-app storage. FileTrans does not request Android's all-files access permission.

## Troubleshoot folder selection and incoming transfers

- With 0.2.2 on both devices, the computer indicates that the receiver is choosing a folder before the phone opens the system picker. If the connection resets, the computer tries to restore the request. Return to FileTrans and tap **Confirm receipt**. Keep both channels open during recovery. Tap a previously authorized folder to skip the system picker.
- Backing out of the picker keeps the current request open. If access fails, the folder becomes unavailable, or temporary files cannot be created, retry or tap **Choose another folder**. Choose a writable local subfolder such as `Documents/FileTrans`. If Android grants only temporary access, you may need to select the folder again next time.
- If the folder still fails, tap **Receive in app**, then **Confirm receipt**. FileTrans only changes destinations when you choose to do so. Progress at the original location remains separate. You can clear it in **History**. Only the original location can reuse those chunks.
- If you press Back at the passcode prompt, open **Transfer queue** and tap **Handle request**. Start again with a new passcode if you reject the request, it times out, the channel closes, the app exits, or recovery fails.
- If the queue keeps waiting for the first chunk to be written, check the receiver's queue and history first. A disk write error during transfer stops the task. FileTrans rechecks written chunks on the next connection. When reporting a problem, include the transfer stage and error text from both devices. Redact personal details and never share the passcode.

## Send from your phone

Choose files or folders from the **+** menu, or share them from another app. FileTrans reads the source through Android's document APIs. File data bypasses Flutter. Leave the originals unchanged while sending. Files that support random access need no extra in-app copy. If sharing permission expires, reselect the original files in **History**.

For sources that support only sequential reads, choose **Compatibility mode** on the failed transfer and confirm the copy. This requires space for roughly one additional copy. FileTrans deletes the temporary copy after a successful transfer. If you pause the transfer or it fails, keep the copy to resume later or remove it in **Settings → Storage management**. You can also decide whether to remove imports from older versions.

## Resume transfers and manage older files

- Closing the channel disconnects the devices. Have the sender start again with a new passcode and choose the same destination on the receiver. If the manifest matches, FileTrans verifies existing chunks and transfers only missing or damaged ones. Choose in-app storage for interrupted transfers previously saved there.
- If Android revokes access, select the original folder again. Moving or deleting temporary items can invalidate progress. Android may also remove downloads left unpublished for a long time. Check the destination first, then clear that transfer's progress in **History** and resend.
- Older downloads stay in place. Export them one batch at a time in **Settings → Storage management**. Exporting temporarily requires room for two copies. FileTrans reads back each exported file and verifies its SHA-256 digest before asking whether to remove the in-app copy. Cancelling, choosing to keep the files, or encountering an error leaves the originals in the app. A failed export can leave partial output in the selected folder.
- **Storage management** lists the logical sizes of private downloads, legacy imports, and the compatibility cache. Clear temporary data for incomplete transfers separately in **History**. Make sure you no longer need the saved progress first.

## Test on a physical device without USB

1. After updating in place, check your history, in-app files, and device name. Use non-sensitive samples and keep your existing data for now.
2. Send one 256 MiB random file from the computer. Check that the file appears in Downloads and that in-app storage has not grown by another 256 MiB. Send it again under the same name and verify that the original is intact.
3. Send a folder containing Chinese names, an empty file, and an empty folder. Then send several separate files. Check the folder structure and name conflicts. Select the received items in Android's system picker and send them back to the computer. Follow the [round-trip test](setup-ubuntu.md) to compare the contents.
4. Close the channel during transfer, restart the phone, and resume with a new passcode. Test both a single download and an authorized folder. Also test rejection, revoked permissions, screen lock, low storage, and clearing one incomplete transfer. Check that other files in the same folder remain unchanged.
5. Export a non-critical older batch, choose to keep the originals, and check the system copies. Export another batch and remove the in-app copies after verification. Check that the system copies still open.

For Android platform details, see the [system file picker](https://developer.android.com/training/data-storage/shared/documents-files), [ContentResolver](https://developer.android.com/reference/android/content/ContentResolver), [pending MediaStore items](https://developer.android.com/reference/android/provider/MediaStore.MediaColumns#IS_PENDING), and [renaming documents](https://developer.android.com/reference/android/provider/DocumentsContract#renameDocument(android.content.ContentResolver,%20android.net.Uri,%20java.lang.String)).
