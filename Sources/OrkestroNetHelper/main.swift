// The network helper: SSH, SFTP and FTP for one tab, in a process of its own.
// Started by the app, which talks to it over its input and output (OrkestroCore/Net).
import OrkestroCore

NetHelperServer().run()
