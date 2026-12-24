# PKG Drop for iPhone — 1.2

A simple passive FTP uploader for transferring your own authorized PS4 PKG
files from iPhone Files to an existing GoldHEN FTP server.

## Setup
1. Enable the FTP server in GoldHEN's server settings on PS4. Make sure your PS4
   and your iPhone are on the same trusted local network. Internet is not needed
   for FTP. A network with client isolation may prevent them communicating.
2. Find the PS4's IP address under Settings > Network > View Connection Status.
3. Sign the unsigned IPA with Signulous and install. Open PKG Drop, enter the IP.
   Default settings: port 2121, anonymous, blank password, /data/pkg.
   If iOS asks, allow Local Network access. Test the connection.
4. Tap Choose PKG from Files. Select a downloaded .pkg file (iCloud-only files may
   need to be downloaded first). If iOS grays out the PKG, tap Other ways to select
   → Select containing folder, choose the folder, then select the PKG in the app.
   Alternatively move the file in Files to On My iPhone > PKG Drop and use
   Browse PKG Drop app folder. Import a copy is also available, but can use an
   additional full file's worth of iPhone storage.
5. Tap Upload to PS4 and keep the app in the foreground. The screen stays awake
   during the operation. The app streams the file without making a full local
   duplicate. A short ASCII name and unique suffix avoid filename collisions. It uploads to .part
   first, then renames after FTP completion and a size check when supported.
   The uploader uses an absolute path first, retrying a relative path after an
   explicit pre-transfer refusal. If FTP 550 persists it reports both responses.
6. After completion, use the GoldHEN Package Installer on PS4 to install the
   uploaded file. PKG Drop transfers files; it does not install them itself,
   bypass licensing checks, or download packages. Sufficient PS4 storage and a
   compatible, authorized package are required.

If canceled or interrupted, a .part file may remain; remove that incomplete file
using your authorized PS4 file manager before retrying if space is limited.
The app may be suspended if backgrounded or locked.
FTP is unencrypted; do not expose the server to the internet. Disable the
GoldHEN FTP server when done.

## Build
Push this project to the separate ps4-pkg-drop branch of the existing project.
The workflow compiles an unsigned ARM64 iOS 26 IPA on GitHub Actions. Download the
artifact and extract the IPA. Sign with Signulous. No private certificates needed
in Actions. Existing main branch USB Gaming Bridge project is not changed.

## Validation
Portable FTP integration tests exercise login, binary uploads, directory
creation, EPSV/PASV fallback, progress, size verification, name conflicts and
cancellation. They use a local scripted mock server. Physical PS4 and iPhone
testing are not performed by CI. Plain FTP only; no FTP TLS or SFTP.
