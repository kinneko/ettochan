// SPDX-License-Identifier: Apache-2.0 (br2-jarvis; see NOTICE)
//! A small HTTP/1.1 server on std: a thread a connection, keep-alive, Content-Length or chunked bodies, and chunked
//! answers for audio sent while it is made. Enough for the OpenAI-style clients on the USB link; no TLS.
use std::io::{self, BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::Arc;
use std::time::Duration;

const MAX_BODY: usize = 32 << 20;
const MAX_LINE: u64 = 16 << 10;
const MAX_HEADERS: usize = 100;
const IDLE: Duration = Duration::from_secs(60);

pub struct Request {
    pub method: String,
    /// Without the query and a trailing slash.
    pub path: String,
    pub headers: Vec<(String, String)>,
    pub body: Vec<u8>,
    http10: bool,
}

impl Request {
    pub fn header(&self, name: &str) -> Option<&str> {
        self.headers.iter().find(|(k, _)| k.eq_ignore_ascii_case(name)).map(|(_, v)| v.as_str())
    }
    fn close(&self) -> bool {
        self.http10 || self.header("connection").is_some_and(|v| v.eq_ignore_ascii_case("close"))
    }
}

/// Where a handler writes its one answer.
pub struct Reply<'a> {
    out: &'a mut TcpStream,
    close: bool,
    http10: bool,
    head: bool,
}

fn reason(code: u16) -> &'static str {
    match code {
        200 => "OK",
        400 => "Bad Request",
        404 => "Not Found",
        405 => "Method Not Allowed",
        413 => "Payload Too Large",
        _ => "Internal Server Error",
    }
}

impl Reply<'_> {
    pub fn send(&mut self, code: u16, ctype: &str, body: &[u8]) -> io::Result<()> {
        let close = if self.close { "Connection: close\r\n" } else { "" };
        let mut b = format!(
            "HTTP/1.1 {code} {}\r\nContent-Type: {ctype}\r\nContent-Length: {}\r\n{close}\r\n",
            reason(code),
            body.len()
        )
        .into_bytes();
        if !self.head {
            b.extend_from_slice(body);
        }
        self.out.write_all(&b)
    }

    pub fn json(&mut self, code: u16, v: &serde_json::Value) -> io::Result<()> {
        self.send(code, "application/json; charset=utf-8", v.to_string().as_bytes())
    }

    pub fn error(&mut self, code: u16, message: &str) -> io::Result<()> {
        let kind = if code >= 500 { "server_error" } else { "invalid_request_error" };
        self.json(code, &serde_json::json!({"error": {"message": message, "type": kind}}))
    }

    /// Starts a 200 answer whose length is not known yet (chunked; for HTTP/1.0, up to the end of the connection).
    pub fn start(&mut self, ctype: &str) -> io::Result<()> {
        if self.http10 {
            self.close = true;
        }
        let te = if self.http10 { "" } else { "Transfer-Encoding: chunked\r\n" };
        let close = if self.close { "Connection: close\r\n" } else { "" };
        write!(self.out, "HTTP/1.1 200 OK\r\nContent-Type: {ctype}\r\n{te}{close}\r\n")
    }

    pub fn chunk(&mut self, data: &[u8]) -> io::Result<()> {
        if data.is_empty() {
            return Ok(());
        }
        if self.http10 {
            return self.out.write_all(data);
        }
        let mut b = format!("{:x}\r\n", data.len()).into_bytes();
        b.extend_from_slice(data);
        b.extend_from_slice(b"\r\n");
        self.out.write_all(&b)
    }

    pub fn finish(&mut self) -> io::Result<()> {
        if self.http10 { Ok(()) } else { self.out.write_all(b"0\r\n\r\n") }
    }
}

fn bad(m: &str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, m)
}

fn line(r: &mut impl BufRead) -> io::Result<Option<String>> {
    let mut b = Vec::new();
    if r.take(MAX_LINE).read_until(b'\n', &mut b)? == 0 {
        return Ok(None);
    }
    if b.pop() != Some(b'\n') {
        return Err(bad("line too long or cut off"));
    }
    if b.last() == Some(&b'\r') {
        b.pop();
    }
    String::from_utf8(b).map(Some).map_err(|_| bad("header is not UTF-8"))
}

/// The next request of a connection; None at its end. `go_on` answers "Expect: 100-continue".
fn read_request(r: &mut impl BufRead, mut go_on: impl FnMut() -> io::Result<()>) -> io::Result<Option<Request>> {
    let Some(first) = line(r)? else { return Ok(None) };
    let mut p = first.split_whitespace();
    let (Some(method), Some(target), Some(version)) = (p.next(), p.next(), p.next()) else {
        return Err(bad("bad request line"));
    };
    let path = target.split('?').next().unwrap_or("").trim_end_matches('/').to_string();
    let mut q = Request {
        method: method.to_string(),
        path,
        headers: Vec::new(),
        body: Vec::new(),
        http10: version == "HTTP/1.0",
    };
    loop {
        let l = line(r)?.ok_or_else(|| bad("cut off in the headers"))?;
        if l.is_empty() {
            break;
        }
        if q.headers.len() >= MAX_HEADERS {
            return Err(bad("too many headers"));
        }
        let (k, v) = l.split_once(':').ok_or_else(|| bad("bad header"))?;
        q.headers.push((k.trim().to_string(), v.trim().to_string()));
    }
    let chunked = q.header("transfer-encoding").is_some_and(|v| v.to_ascii_lowercase().contains("chunked"));
    let length = match q.header("content-length") {
        Some(v) if !chunked => v.parse::<usize>().map_err(|_| bad("bad Content-Length"))?,
        _ => 0,
    };
    if length > MAX_BODY {
        return Err(io::Error::new(io::ErrorKind::FileTooLarge, "body too large"));
    }
    if (chunked || length > 0) && q.header("expect").is_some_and(|v| v.eq_ignore_ascii_case("100-continue")) {
        go_on()?;
    }
    if chunked {
        loop {
            let l = line(r)?.ok_or_else(|| bad("cut off in a chunk"))?;
            let n = usize::from_str_radix(l.split(';').next().unwrap_or("").trim(), 16).map_err(|_| bad("bad chunk"))?;
            if n > MAX_BODY - q.body.len() {
                return Err(io::Error::new(io::ErrorKind::FileTooLarge, "body too large"));
            }
            if n == 0 {
                while line(r)?.is_some_and(|l| !l.is_empty()) {}
                break;
            }
            let at = q.body.len();
            q.body.resize(at + n, 0);
            r.read_exact(&mut q.body[at..])?;
            line(r)?;
        }
    } else {
        // Grows as the data comes, not by what the header claims.
        r.take(length as u64).read_to_end(&mut q.body)?;
        if q.body.len() != length {
            return Err(bad("cut off in the body"));
        }
    }
    Ok(Some(q))
}

fn connection<H: Fn(&Request, &mut Reply) -> io::Result<()>>(stream: TcpStream, handler: &H) -> io::Result<()> {
    stream.set_nodelay(true)?;
    stream.set_read_timeout(Some(IDLE))?;
    stream.set_write_timeout(Some(IDLE))?;
    let mut out = stream.try_clone()?;
    let mut reader = BufReader::new(stream);
    loop {
        let q = match read_request(&mut reader, || (&out).write_all(b"HTTP/1.1 100 Continue\r\n\r\n")) {
            Ok(Some(q)) => q,
            Ok(None) => return Ok(()),
            Err(e) => {
                let code = match e.kind() {
                    io::ErrorKind::InvalidData => 400,
                    io::ErrorKind::FileTooLarge => 413,
                    _ => return Ok(()), // idle, or gone
                };
                return Reply { out: &mut out, close: true, http10: false, head: false }.error(code, &e.to_string());
            }
        };
        let mut reply = Reply { out: &mut out, close: q.close(), http10: q.http10, head: q.method == "HEAD" };
        handler(&q, &mut reply)?;
        if reply.close {
            return Ok(());
        }
    }
}

pub fn serve<H>(listener: TcpListener, handler: H) -> !
where
    H: Fn(&Request, &mut Reply) -> io::Result<()> + Send + Sync + 'static,
{
    let handler = Arc::new(handler);
    loop {
        match listener.accept() {
            Ok((s, peer)) => {
                let h = handler.clone();
                let made = std::thread::Builder::new().name("http".into()).spawn(move || {
                    if let Err(e) = connection(s, &*h) {
                        eprintln!("{peer}: {e}");
                    }
                });
                if let Err(e) = made {
                    eprintln!("thread: {e}");
                }
            }
            Err(e) => {
                eprintln!("accept: {e}");
                std::thread::sleep(Duration::from_millis(100));
            }
        }
    }
}

fn find(b: &[u8], what: &[u8], from: usize) -> Option<usize> {
    b.get(from..)?.windows(what.len()).position(|w| w == what).map(|i| i + from)
}

/// name="..." of a Content-Disposition (or boundary=... of a Content-Type), quoted or not.
fn param(header: &str, name: &str) -> Option<String> {
    header.split(';').skip(1).find_map(|p| {
        let (k, v) = p.split_once('=')?;
        k.trim().eq_ignore_ascii_case(name).then(|| v.trim().trim_matches('"').to_string())
    })
}

/// The fields of a multipart/form-data body: name -> bytes.
pub fn multipart(ctype: &str, body: &[u8]) -> Result<Vec<(String, Vec<u8>)>, String> {
    let boundary = param(ctype, "boundary").filter(|b| !b.is_empty()).ok_or("multipart without a boundary")?;
    let open = format!("--{boundary}").into_bytes();
    let next = format!("\r\n--{boundary}").into_bytes();
    let mut at = find(body, &open, 0).ok_or("multipart boundary not found")? + open.len();
    let mut out = Vec::new();
    while !body[at..].starts_with(b"--") {
        let head = find(body, b"\r\n", at).ok_or("bad multipart")? + 2;
        // A part without headers starts with the blank line itself.
        let (names, start) = if body[head..].starts_with(b"\r\n") {
            (&body[head..head], head + 2)
        } else {
            let e = find(body, b"\r\n\r\n", head).ok_or("bad multipart header")?;
            (&body[head..e], e + 4)
        };
        let end = find(body, &next, start).ok_or("multipart cut off")?;
        let names = String::from_utf8_lossy(names);
        let name = names.split("\r\n").find_map(|l| {
            let (k, v) = l.split_once(':')?;
            k.trim().eq_ignore_ascii_case("content-disposition").then(|| param(v, "name"))?
        });
        if let Some(name) = name {
            out.push((name, body[start..end].to_vec()));
        }
        at = end + next.len();
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn req(b: &[u8]) -> io::Result<Option<Request>> {
        read_request(&mut BufReader::new(b), || Ok(()))
    }

    #[test]
    fn requests() {
        let q = req(b"POST /v1/audio/speech/?a=b HTTP/1.1\r\nContent-Length: 3\r\n\r\nabcrest").unwrap().unwrap();
        assert_eq!((q.path.as_str(), q.body.as_slice(), q.close()), ("/v1/audio/speech", &b"abc"[..], false));
        let q = req(b"POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n2\r\nab\r\n1;x\r\nc\r\n0\r\n\r\n").unwrap().unwrap();
        assert_eq!(q.body, b"abc");
        assert!(req(b"").unwrap().is_none());
        assert!(req(b"POST / HTTP/1.1\r\nContent-Length: 9\r\n\r\nabc").is_err());
        assert!(req(b"POST / HTTP/1.1\r\nContent-Length: 99999999999\r\n\r\n").is_err());
        assert!(req(b"POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\nffffffffffffffff\r\n").is_err());
        assert!(req(b"nonsense\r\n\r\n").is_err());
    }

    #[test]
    fn multiparts() {
        let b = b"--X\r\nContent-Disposition: form-data; name=\"language\"\r\nContent-Length: 2\r\n\r\nja\r\n--X\r\ncontent-disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\nRI\r\n\r\nFF\r\n--X--\r\n";
        let f = multipart("multipart/form-data; boundary=X", b).unwrap();
        assert_eq!(f, vec![("language".into(), b"ja".to_vec()), ("file".into(), b"RI\r\n\r\nFF".to_vec())]);
        assert_eq!(multipart("multipart/form-data; boundary=\"X\"", b).unwrap().len(), 2);
        assert!(multipart("multipart/form-data", b).is_err());
        assert!(multipart("multipart/form-data; boundary=X", b"--X").is_err());
        assert!(multipart("multipart/form-data; boundary=X", b"--X\r\n\r\nabc").is_err());
    }
}
