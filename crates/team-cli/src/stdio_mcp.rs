use std::io::{BufRead, Write};
use std::path::PathBuf;

use serde_json::{Value, json};
use team_model::error::{Error, FileAction, PlatformReason};

pub const PROTOCOL: &str = "2025-06-18";

pub struct Request {
    pub id: Option<Value>,
    pub method: Option<String>,
    pub params: Value,
}

pub fn parse(line: &str) -> Result<Request, Value> {
    let request: Value = serde_json::from_str(line)
        .map_err(|cause| failure(&Value::Null, -32700, &format!("parse error: {cause}")))?;
    Ok(Request {
        id: request.get("id").cloned(),
        method: request
            .get("method")
            .and_then(Value::as_str)
            .map(str::to_owned),
        params: request.get("params").cloned().unwrap_or(Value::Null),
    })
}

pub fn next_line(input: &mut dyn BufRead) -> Result<Option<String>, Error> {
    let mut line = String::new();
    loop {
        line.clear();
        let read = input
            .read_line(&mut line)
            .map_err(|error| stream_failed(FileAction::Read, "/dev/stdin", &error))?;
        if read == 0 {
            return Ok(None);
        }
        if !line.trim().is_empty() {
            return Ok(Some(line));
        }
    }
}

pub fn write_answer(output: &mut dyn Write, answer: &Value) -> Result<(), Error> {
    let mut line = answer.to_string();
    line.push('\n');
    output
        .write_all(line.as_bytes())
        .and_then(|()| output.flush())
        .map_err(|error| stream_failed(FileAction::Append, "/dev/stdout", &error))
}

pub fn result(id: &Value, result: Value) -> Value {
    json!({"jsonrpc": "2.0", "id": id, "result": result})
}

pub fn failure(id: &Value, code: i64, message: &str) -> Value {
    json!({"jsonrpc": "2.0", "id": id, "error": {"code": code, "message": message}})
}

pub fn text(words: &str, error: bool) -> Value {
    json!({"content": [{"type": "text", "text": words}], "isError": error})
}

pub fn initialize(params: &Value, name: &str, instructions: Option<&str>) -> Value {
    let mut answer = json!({
        "protocolVersion": params
            .get("protocolVersion")
            .and_then(Value::as_str)
            .unwrap_or(PROTOCOL),
        "capabilities": {"tools": {}},
        "serverInfo": {"name": name, "version": env!("CARGO_PKG_VERSION")},
    });
    if let (Some(instructions), Some(object)) = (instructions, answer.as_object_mut()) {
        object.insert("instructions".to_owned(), json!(instructions));
    }
    answer
}

pub fn tools_list(tool: Value) -> Value {
    json!({"tools": [tool]})
}

pub fn no_method(id: &Value, method: Option<&str>) -> Value {
    failure(
        id,
        -32601,
        &format!("no method {}", method.unwrap_or("named")),
    )
}

pub fn no_tool(id: &Value, name: Option<&str>, tool: &str) -> Value {
    failure(
        id,
        -32602,
        &format!(
            "no tool {}: the one tool is {tool}",
            name.unwrap_or("named")
        ),
    )
}

pub fn stream_failed(
    action: FileAction,
    path: impl Into<PathBuf>,
    error: &std::io::Error,
) -> Error {
    Error::from(PlatformReason::PathUnavailable {
        action,
        path: path.into(),
        cause: error.to_string(),
    })
}
