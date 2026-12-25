/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 * SPDX-FileCopyrightText: 2026 Oculus Desktop Project
 */

/*
 * A print server with one printer and two jobs, speaking IPP on a socket of its own. libcups calls block, so
 * it answers from threads rather than the main loop.
 */
namespace FakeCups {
    private const uint8 OPERATION_GROUP = 0x01;
    private const uint8 JOB_GROUP = 0x02;
    private const uint8 END = 0x03;
    private const uint8 PRINTER_GROUP = 0x04;
    private const uint8 SUBSCRIPTION_GROUP = 0x06;

    private const uint8 INTEGER = 0x21;
    private const uint8 BOOLEAN = 0x22;
    private const uint8 ENUM = 0x23;
    private const uint8 TEXT = 0x41;
    private const uint8 NAME = 0x42;
    private const uint8 KEYWORD = 0x44;
    private const uint8 URI = 0x45;
    private const uint8 CHARSET = 0x47;
    private const uint8 LANGUAGE = 0x48;
    private const uint8 MIMETYPE = 0x49;

    private class Message {
        public ByteArray bytes = new ByteArray ();

        public void raw (uint8[] data) {
            bytes.append (data);
        }

        public void byte (uint8 value) {
            raw ({ value });
        }

        private void short (int value) {
            raw ({ (uint8) (value >> 8), (uint8) value });
        }

        public void word (int32 value) {
            short (value >> 16);
            short (value & 0xffff);
        }

        /* An empty name adds another value to the attribute before */
        private void value (uint8 tag, string name, uint8[] data) {
            byte (tag);
            short (name.length);
            raw (name.data);
            short (data.length);
            raw (data);
        }

        public void texts (uint8 tag, string name, string[] values) {
            for (var i = 0; i < values.length; i++) {
                value (tag, i == 0 ? name : "", values[i].data);
            }
        }

        public void text (uint8 tag, string name, string content) {
            texts (tag, name, { content });
        }

        public void numbers (uint8 tag, string name, int[] values) {
            for (var i = 0; i < values.length; i++) {
                var v = values[i];
                value (tag, i == 0 ? name : "", { (uint8) (v >> 24), (uint8) (v >> 16), (uint8) (v >> 8), (uint8) v });
            }
        }

        public void flag (string name, bool set) {
            value (BOOLEAN, name, { set ? 1 : 0 });
        }
    }

    private void printer (Message m) {
        m.byte (PRINTER_GROUP);
        m.text (NAME, "printer-name", "Office");
        m.text (TEXT, "printer-info", "Office Laser");
        m.text (TEXT, "printer-location", "Room 4");
        m.text (TEXT, "printer-make-and-model", "Acme 3000");
        m.numbers (ENUM, "printer-state", { 3 });
        m.text (KEYWORD, "printer-state-reasons", "none");
        m.flag ("printer-is-accepting-jobs", true);
        m.flag ("printer-is-shared", false);
    }

    private void job (Message m, int id, string title, int state) {
        m.byte (JOB_GROUP);
        m.numbers (INTEGER, "job-id", { id });
        m.text (NAME, "job-name", title);
        m.text (URI, "job-printer-uri", "ipp://localhost/printers/Office");
        m.text (NAME, "job-originating-user-name", Environment.get_user_name ());
        m.text (MIMETYPE, "document-format", "application/pdf");
        m.numbers (ENUM, "job-state", { state });
        m.numbers (INTEGER, "time-at-creation", { 1700000000 });
        m.numbers (INTEGER, "time-at-completed", { state == 9 ? 1700000100 : 0 });
    }

    private void ppd (Message m, string name, string make, string make_and_model) {
        m.byte (PRINTER_GROUP);
        m.text (NAME, "ppd-name", name);
        m.text (LANGUAGE, "ppd-natural-language", "en");
        m.text (TEXT, "ppd-make", make);
        m.text (TEXT, "ppd-make-and-model", make_and_model);
        m.text (TEXT, "ppd-device-id", "MFG:%s;".printf (make));
        m.text (TEXT, "ppd-product", "(%s)".printf (make_and_model));
        m.text (TEXT, "ppd-psversion", "(3010) 0");
        m.text (KEYWORD, "ppd-type", "postscript");
        m.numbers (INTEGER, "ppd-model-number", { 1 });
    }

    private uint8[] answer (uint8[] request) {
        var operation = request[2] << 8 | request[3];
        var m = new Message ();
        /* IPP 2.0, successful, the request's own id */
        m.raw ({ 2, 0, 0, 0 });
        m.raw (request[4:8]);
        m.byte (OPERATION_GROUP);
        m.text (CHARSET, "attributes-charset", "utf-8");
        m.text (LANGUAGE, "attributes-natural-language", "en");

        switch (operation) {
            case 0x4001: /* CUPS-Get-Default */
            case 0x4002: /* CUPS-Get-Printers */
                printer (m);
                break;
            case 0x000a: /* Get-Jobs */
                job (m, 11, "report.pdf", 5);
                job (m, 12, "photo.pdf", 9);
                break;
            case 0x000b: /* Get-Printer-Attributes */
                printer (m);
                m.texts (NAME, "marker-colors", { "#000000", "#00FFFF" });
                m.numbers (INTEGER, "marker-levels", { 40, 90 });
                m.numbers (INTEGER, "marker-high-levels", { 100, 100 });
                m.numbers (INTEGER, "marker-low-levels", { 0, 0 });
                m.texts (NAME, "marker-names", { "Black", "Cyan" });
                m.numbers (INTEGER, "number-up-supported", { 1, 2, 4 });
                m.numbers (INTEGER, "number-up-default", { 2 });
                m.texts (KEYWORD, "sides-supported", { "one-sided", "two-sided-long-edge", "two-sided-short-edge" });
                m.text (KEYWORD, "sides-default", "two-sided-long-edge");
                m.numbers (ENUM, "orientation-requested-supported", { 3, 4 });
                m.numbers (ENUM, "orientation-requested-default", { 4 });
                m.texts (KEYWORD, "output-bin-supported", { "face-up", "face-down" });
                m.text (KEYWORD, "output-bin-default", "face-down");
                break;
            case 0x400c: /* CUPS-Get-PPDs */
                ppd (m, "acme-3000.ppd", "Acme", "Acme 3000 Pro");
                ppd (m, "acme-100.ppd", "Acme", "Acme 100 (recommended)");
                ppd (m, "zeta.ppd", "Zeta", "Zeta One");
                break;
            case 0x0016: /* Create-Printer-Subscriptions */
                m.byte (SUBSCRIPTION_GROUP);
                m.numbers (INTEGER, "notify-subscription-id", { 1 });
                break;
        }

        m.byte (END);
        return m.bytes.data;
    }

    private void serve (Socket socket) {
        var connection = SocketConnection.factory_create_connection (socket);
        var input = new DataInputStream (connection.input_stream);
        input.set_newline_type (DataStreamNewlineType.CR_LF);
        var output = connection.output_stream;
        try {
            while (true) {
                var line = input.read_line ();
                if (line == null) {
                    return;
                }

                var length = 0;
                var chunked = false;
                var expects = false;
                while ((line = input.read_line ()) != null && line != "") {
                    var header = line.down ();
                    if (header.has_prefix ("content-length:")) {
                        length = int.parse (header.substring (15).strip ());
                    } else if (header.has_prefix ("transfer-encoding:")) {
                        chunked = "chunked" in header;
                    } else if (header.has_prefix ("expect:")) {
                        expects = true;
                    }
                }

                if (expects) {
                    output.write_all ("HTTP/1.1 100 Continue\r\n\r\n".data, null);
                }

                var body = new ByteArray ();
                if (chunked) {
                    while (true) {
                        var size = (int) uint64.parse (input.read_line ().strip (), 16);
                        if (size > 0) {
                            var chunk = new uint8[size];
                            input.read_all (chunk, null);
                            body.append (chunk);
                        }

                        input.read_line ();
                        if (size == 0) {
                            break;
                        }
                    }
                } else if (length > 0) {
                    var data = new uint8[length];
                    input.read_all (data, null);
                    body.append (data);
                }

                if (body.len < 8) {
                    return;
                }

                var reply = answer (body.data);
                var head = "HTTP/1.1 200 OK\r\nContent-Type: application/ipp\r\nContent-Length: %d\r\n\r\n"
                    .printf (reply.length);
                output.write_all (head.data, null);
                output.write_all (reply, null);
            }
        } catch (Error e) {
            debug ("%s", e.message);
        }
    }

    public void start (string path) throws Error {
        var listener = new Socket (SocketFamily.UNIX, SocketType.STREAM, SocketProtocol.DEFAULT);
        listener.bind (new UnixSocketAddress (path), false);
        listener.listen ();
        new Thread<void> ("fake-cups", () => {
            while (true) {
                try {
                    var client = listener.accept ();
                    new Thread<void> ("fake-cups-client", () => serve (client));
                } catch (Error e) {
                    return;
                }
            }
        });
    }
}
