//! HTTP API. A line-for-line port of the router and handlers in
//! embedded/src/main.cpp, so clients see the same status codes, bodies and
//! validation rules as the real board. See embedded/API.md.

use std::io::Read;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde_json::{json, Map, Value};
use tiny_http::{Header, Request, Response, Server};

use crate::effect::{self, LightMode};
use crate::state::*;

const MAX_BODY: usize = 4096;

pub struct Reply {
    pub status: u16,
    pub body: Option<String>,
}

fn ok(status: u16, v: Value) -> Reply {
    Reply { status, body: Some(v.to_string()) }
}

fn empty(status: u16) -> Reply {
    Reply { status, body: None }
}

fn err(status: u16, msg: &str) -> Reply {
    ok(status, json!({ "error": msg }))
}

/// Serve requests one at a time, like the board does. Blocks forever.
pub fn serve(server: Server, sim: Arc<Mutex<Sim>>, latency: Duration, on_change: impl Fn()) {
    for request in server.incoming_requests() {
        if !latency.is_zero() {
            std::thread::sleep(latency);
        }
        handle(request, &sim);
        on_change();
    }
}

fn handle(mut request: Request, sim: &Mutex<Sim>) {
    let method = request.method().as_str().to_string();
    let url = request.url().to_string();
    let (mut path, query) = match url.split_once('?') {
        Some((p, q)) => (p.to_string(), q.to_string()),
        None => (url.clone(), String::new()),
    };
    if path.len() > 1 && path.ends_with('/') {
        path.pop();
    }

    let reply = if request.body_length().unwrap_or(0) > MAX_BODY {
        err(413, "body too large")
    } else {
        let mut raw = Vec::new();
        let _ = request.as_reader().take(MAX_BODY as u64 + 1).read_to_end(&mut raw);
        if raw.len() > MAX_BODY {
            err(413, "body too large")
        } else {
            let body = String::from_utf8_lossy(&raw);
            let mut sim = sim.lock().unwrap();
            let reply = route(&mut sim, &method, &path, &query, &body);
            sim.log(format!("{method} {path} -> {}", reply.status));
            reply
        }
    };

    let _ = request.respond(to_response(reply));
}

fn to_response(reply: Reply) -> Response<std::io::Cursor<Vec<u8>>> {
    let body = reply.body.unwrap_or_default();
    let has_body = !body.is_empty();
    let mut resp = Response::from_data(body.into_bytes()).with_status_code(reply.status);
    let mut headers = vec![
        ("Access-Control-Allow-Origin", "*"),
        ("Access-Control-Allow-Methods", "GET, POST, PATCH, DELETE, OPTIONS"),
        ("Access-Control-Allow-Headers", "Content-Type"),
        ("Connection", "close"),
    ];
    if has_body {
        headers.push(("Content-Type", "application/json"));
    }
    for (k, v) in headers {
        resp.add_header(Header::from_bytes(k.as_bytes(), v.as_bytes()).unwrap());
    }
    resp
}

pub fn route(sim: &mut Sim, method: &str, path: &str, query: &str, body: &str) -> Reply {
    if method == "OPTIONS" {
        return empty(204); // CORS preflight
    }

    match path {
        "/" => match method {
            "GET" => info(sim),
            _ => err(405, "use GET"),
        },
        "/fixture-types" => match method {
            "GET" => fixture_types(),
            _ => err(405, "use GET"),
        },
        "/fixtures" => match method {
            "GET" => ok(200, Value::Array(sim.sorted_fixtures().iter().map(|f| fixture_json(sim, f)).collect())),
            "POST" => create_fixture(sim, body),
            _ => err(405, "use GET or POST"),
        },
        "/dmx" => match method {
            "GET" => get_dmx(sim, query),
            "POST" => set_dmx(sim, body),
            _ => err(405, "use GET or POST"),
        },
        "/blackout" => match method {
            "POST" => {
                sim.blackout();
                empty(204)
            }
            _ => err(405, "use POST"),
        },
        "/mode" => match method {
            "GET" => ok(200, mode_json(sim)),
            "PATCH" => update_mode(sim, body),
            _ => err(405, "use GET or PATCH"),
        },
        _ if path.starts_with("/fixtures/") => {
            let idx = parse_uint(&path[10..])
                .and_then(|id| u16::try_from(id).ok())
                .and_then(|id| sim.find_fixture(id));
            let Some(idx) = idx else { return err(404, "no such fixture") };
            match method {
                "GET" => ok(200, fixture_json(sim, &sim.fixtures[idx])),
                "PATCH" => update_fixture(sim, idx, body),
                "DELETE" => {
                    sim.remove_fixture(idx);
                    empty(204)
                }
                _ => err(405, "use GET, PATCH, or DELETE"),
            }
        }
        _ => err(404, "not found"),
    }
}

// ---------------------------------------------------------------------------
// Helpers (same semantics as the firmware's)
// ---------------------------------------------------------------------------

/// Strict non-negative integer, at most 6 digits.
fn parse_uint(s: &str) -> Option<i64> {
    if s.is_empty() || s.len() > 6 || !s.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    s.parse().ok()
}

fn query_param<'a>(query: &'a str, key: &str) -> &'a str {
    query
        .split('&')
        .find_map(|pair| pair.strip_prefix(key).and_then(|rest| rest.strip_prefix('=')))
        .unwrap_or("")
}

/// A JSON integer that fits in an int (ArduinoJson's `is<int>()`).
fn as_int(v: &Value) -> Option<i64> {
    v.as_i64().filter(|n| i32::try_from(*n).is_ok())
}

fn is_dmx_value(v: &Value) -> bool {
    matches!(as_int(v), Some(0..=255))
}

fn get<'a>(req: &'a Value, key: &str) -> &'a Value {
    req.get(key).unwrap_or(&Value::Null)
}

fn fixture_json(sim: &Sim, f: &Fixture) -> Value {
    let t = f.ty();
    json!({
        "id": f.id,
        "name": f.name,
        "type": t.key,
        "address": f.address,
        "channelCount": t.channel_count(),
        "channels": t.channels,
        "values": sim.fixture_values(f),
    })
}

// ---------------------------------------------------------------------------
// Handlers
// ---------------------------------------------------------------------------

fn info(sim: &Sim) -> Reply {
    ok(200, json!({
        "name": "DMXtra",
        "firmware": FIRMWARE_VERSION,
        "universeSize": UNIVERSE_SIZE,
        "maxFixtures": MAX_FIXTURES,
        "fixtureCount": sim.fixtures.len(),
        "mode": sim.mode.mode.key(),
    }))
}

fn fixture_types() -> Reply {
    let types: Vec<Value> = FIXTURE_TYPES
        .iter()
        .map(|t| {
            json!({
                "type": t.key,
                "label": t.label,
                "channelCount": t.channel_count(),
                "channels": t.channels,
            })
        })
        .collect();
    ok(200, Value::Array(types))
}

fn create_fixture(sim: &mut Sim, body: &str) -> Reply {
    let Ok(req) = serde_json::from_str::<Value>(body) else {
        return err(400, "body must be JSON like {\"name\":\"Wash 3\",\"type\":\"rgb\",\"address\":7}");
    };

    let name = get(&req, "name").as_str().unwrap_or("");
    if name.is_empty() || name.len() > MAX_NAME_LEN {
        return err(400, "name is required (1-31 characters)");
    }
    let Some(type_idx) = get(&req, "type").as_str().and_then(find_type) else {
        return err(400, "type must be one of the keys from GET /fixture-types");
    };
    let Some(address) = as_int(get(&req, "address")) else {
        return err(400, "address is required");
    };
    let count = FIXTURE_TYPES[type_idx].channel_count();
    if !address_fits(address, count) {
        return err(400, "fixture does not fit in the universe at that address");
    }
    let address = address as usize;
    if sim.overlaps(address, count, None) {
        return err(409, "address overlaps another fixture");
    }
    let Some(idx) = sim.add_fixture(name, type_idx, address) else {
        return err(507, "patch is full");
    };
    ok(201, fixture_json(sim, &sim.fixtures[idx]))
}

/// PATCH body may contain any of: name, address, values.
/// Everything is validated before anything is applied.
fn update_fixture(sim: &mut Sim, idx: usize, body: &str) -> Reply {
    let req: Map<String, Value> = match serde_json::from_str::<Value>(body) {
        Ok(Value::Object(m)) => m,
        _ => return err(400, "body must be a JSON object"),
    };
    let req = Value::Object(req);
    let f = sim.fixtures[idx].clone();
    let count = f.ty().channel_count();

    let mut new_name = None;
    if !get(&req, "name").is_null() {
        match get(&req, "name").as_str() {
            Some(n) if !n.is_empty() && n.len() <= MAX_NAME_LEN => new_name = Some(n.to_string()),
            _ => return err(400, "name must be 1-31 characters"),
        }
    }

    let mut new_address = None;
    if !get(&req, "address").is_null() {
        let Some(a) = as_int(get(&req, "address")) else {
            return err(400, "address must be an integer");
        };
        if !address_fits(a, count) {
            return err(400, "fixture does not fit in the universe at that address");
        }
        if sim.overlaps(a as usize, count, Some(f.id)) {
            return err(409, "address overlaps another fixture");
        }
        new_address = Some(a as usize);
    }

    let mut values = None;
    if !get(&req, "values").is_null() {
        match get(&req, "values").as_array() {
            Some(arr) if arr.len() == count => {
                if arr.iter().any(|v| !v.is_null() && !is_dmx_value(v)) {
                    return err(400, "values must be integers 0-255 or null");
                }
                values = Some(arr.clone());
            }
            _ => return err(400, "values must be an array with one entry per channel"),
        }
    }

    if new_name.is_none() && new_address.is_none() && values.is_none() {
        return err(400, "provide at least one of name, address, values");
    }

    // Apply
    if let Some(n) = new_name {
        sim.fixtures[idx].name = n;
    }
    if let Some(a) = new_address {
        // The fixture's current look and its light move with it; old channels go dark.
        sim.move_fixture(idx, a);
    }
    if let Some(vals) = values {
        let addr = sim.fixtures[idx].address;
        for (i, v) in vals.iter().enumerate() {
            if let Some(n) = as_int(v) {
                sim.universe[addr - 1 + i] = n as u8;
            }
        }
    }
    ok(200, fixture_json(sim, &sim.fixtures[idx]))
}

/// GET /dmx?start=1&count=512
fn get_dmx(sim: &Sim, query: &str) -> Reply {
    let s = query_param(query, "start");
    let c = query_param(query, "count");
    let start = if s.is_empty() { Some(1) } else { parse_uint(s) };
    let size = UNIVERSE_SIZE as i64;
    let count = match (c.is_empty(), start) {
        (true, Some(st)) => Some(size - st + 1),
        (true, None) => None,
        (false, _) => parse_uint(c),
    };
    let (Some(start), Some(count)) = (start, count) else {
        return err(400, "start/count out of range (channels are 1-512)");
    };
    if start < 1 || start > size || count < 1 || start + count - 1 > size {
        return err(400, "start/count out of range (channels are 1-512)");
    }
    let from = (start - 1) as usize;
    let values = &sim.universe[from..from + count as usize];
    ok(200, json!({ "start": start, "values": values }))
}

/// POST /dmx {"start":1,"values":[255,0,0]}
fn set_dmx(sim: &mut Sim, body: &str) -> Reply {
    let Ok(req) = serde_json::from_str::<Value>(body) else {
        return err(400, "body must be JSON like {\"start\":1,\"values\":[255,0,0]}");
    };
    let start = as_int(get(&req, "start")).unwrap_or(1);
    let values = match get(&req, "values").as_array() {
        Some(v) if !v.is_empty() => v,
        _ => return err(400, "values must be a non-empty array"),
    };
    if start < 1 || start + values.len() as i64 - 1 > UNIVERSE_SIZE as i64 {
        return err(400, "start/values out of range (channels are 1-512)");
    }
    if !values.iter().all(is_dmx_value) {
        return err(400, "values must be integers 0-255");
    }
    for (i, v) in values.iter().enumerate() {
        sim.universe[start as usize - 1 + i] = as_int(v).unwrap() as u8;
    }
    ok(200, json!({ "start": start, "count": values.len() }))
}

fn mode_json(sim: &Sim) -> Value {
    let m = &sim.mode;
    let level = if m.mode == LightMode::Beat { sim.audio.level } else { 0 };
    json!({
        "mode": m.mode.key(),
        "colors": m.colors,
        "spread": m.spread,
        "fadeMs": m.fade_ms,
        "sensitivity": m.sensitivity,
        "decayMs": m.decay_ms,
        "audio": { "level": level, "beats": sim.audio.beats },
    })
}

/// An optional whole-number field in [lo, hi]: Ok(None) if absent, Err if invalid.
fn int_field(req: &Value, key: &str, (lo, hi): (i64, i64)) -> Result<Option<i64>, Reply> {
    let v = get(req, key);
    if v.is_null() {
        return Ok(None);
    }
    match as_int(v) {
        Some(n) if (lo..=hi).contains(&n) => Ok(Some(n)),
        _ => Err(err(400, &format!("{key} must be a whole number {lo}-{hi}"))),
    }
}

/// PATCH /mode: any of mode, colors, spread, fadeMs, sensitivity, decayMs.
/// Everything is validated before anything is applied.
fn update_mode(sim: &mut Sim, body: &str) -> Reply {
    let req = match serde_json::from_str::<Value>(body) {
        Ok(v @ Value::Object(_)) => v,
        _ => return err(400, "body must be a JSON object"),
    };

    let mut mode = None;
    if !get(&req, "mode").is_null() {
        match get(&req, "mode").as_str().and_then(LightMode::from_key) {
            Some(m) => mode = Some(m),
            None => return err(400, "mode must be manual, beat or gradient"),
        }
    }

    let mut colors = None;
    if !get(&req, "colors").is_null() {
        let parsed: Option<Vec<[u8; 3]>> = get(&req, "colors")
            .as_array()
            .filter(|a| (1..=effect::MAX_COLORS).contains(&a.len()))
            .and_then(|a| {
                a.iter()
                    .map(|c| match c.as_array() {
                        Some(rgb) if rgb.len() == 3 && rgb.iter().all(is_dmx_value) => {
                            Some(std::array::from_fn(|k| as_int(&rgb[k]).unwrap() as u8))
                        }
                        _ => None,
                    })
                    .collect()
            });
        match parsed {
            Some(p) => colors = Some(p),
            None => return err(400, "colors must be an array of 1-8 colors, each [red, green, blue] 0-255"),
        }
    }

    let spread = get(&req, "spread");
    if !spread.is_null() && !spread.is_boolean() {
        return err(400, "spread must be true or false");
    }
    let spread = spread.as_bool();

    let fade_ms = match int_field(&req, "fadeMs", effect::FADE_MS) {
        Ok(v) => v,
        Err(e) => return e,
    };
    let sensitivity = match int_field(&req, "sensitivity", effect::SENSITIVITY) {
        Ok(v) => v,
        Err(e) => return e,
    };
    let decay_ms = match int_field(&req, "decayMs", effect::DECAY_MS) {
        Ok(v) => v,
        Err(e) => return e,
    };

    if mode.is_none() && colors.is_none() && spread.is_none() && fade_ms.is_none() && sensitivity.is_none()
        && decay_ms.is_none()
    {
        return err(400, "provide at least one of mode, colors, spread, fadeMs, sensitivity, decayMs");
    }

    // Apply
    if let Some(m) = mode {
        sim.set_light_mode(m);
    }
    if let Some(c) = colors {
        sim.mode.colors = c;
    }
    if let Some(s) = spread {
        sim.mode.spread = s;
    }
    if let Some(v) = fade_ms {
        sim.mode.fade_ms = v as u32;
    }
    if let Some(v) = sensitivity {
        sim.mode.sensitivity = v as u8;
    }
    if let Some(v) = decay_ms {
        sim.mode.decay_ms = v as u32;
    }
    ok(200, mode_json(sim))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn patch(sim: &mut Sim, body: &str) -> (u16, Value) {
        let r = route(sim, "PATCH", "/mode", "", body);
        (r.status, serde_json::from_str(&r.body.unwrap_or_default()).unwrap_or(Value::Null))
    }

    #[test]
    fn mode_starts_manual_and_patches_any_field() {
        let mut sim = Sim::new();
        let r = route(&mut sim, "GET", "/mode", "", "");
        let v: Value = serde_json::from_str(&r.body.unwrap()).unwrap();
        assert_eq!(v["mode"], "manual");
        assert_eq!(v["colors"].as_array().unwrap().len(), 3);

        let (status, v) = patch(&mut sim, r#"{"mode":"gradient","colors":[[1,2,3]],"fadeMs":500,"spread":true}"#);
        assert_eq!(status, 200);
        assert_eq!((v["mode"].as_str(), v["fadeMs"].as_i64(), v["spread"].as_bool()), (Some("gradient"), Some(500), Some(true)));
        assert_eq!(v["colors"], json!([[1, 2, 3]]));
        assert_eq!(v["sensitivity"], 50, "fields not sent are kept");
    }

    #[test]
    fn mode_validation_applies_nothing_on_error() {
        let mut sim = Sim::new();
        for (body, msg) in [
            (r#"{"mode":"disco"}"#, "mode must be manual, beat or gradient"),
            (r#"{"mode":"beat","colors":[]}"#, "colors must be an array of 1-8 colors, each [red, green, blue] 0-255"),
            (r#"{"colors":[[1,2]]}"#, "colors must be an array of 1-8 colors, each [red, green, blue] 0-255"),
            (r#"{"colors":[[1,2,256]]}"#, "colors must be an array of 1-8 colors, each [red, green, blue] 0-255"),
            (r#"{"spread":1}"#, "spread must be true or false"),
            (r#"{"mode":"beat","fadeMs":99}"#, "fadeMs must be a whole number 100-60000"),
            (r#"{"sensitivity":101}"#, "sensitivity must be a whole number 0-100"),
            (r#"{"decayMs":2.5}"#, "decayMs must be a whole number 50-2000"),
            (r#"{}"#, "provide at least one of mode, colors, spread, fadeMs, sensitivity, decayMs"),
            ("[]", "body must be a JSON object"),
        ] {
            let (status, v) = patch(&mut sim, body);
            assert_eq!((status, v["error"].as_str()), (400, Some(msg)), "{body}");
        }
        assert_eq!(sim.mode.mode, LightMode::Manual);
    }

    #[test]
    fn effects_leave_the_manual_values_alone_and_blackout_ends_them() {
        let mut sim = Sim::new();
        route(&mut sim, "POST", "/dmx", "", r#"{"values":[10,20,30]}"#);
        patch(&mut sim, r#"{"mode":"gradient","colors":[[255,0,0]]}"#);
        assert_eq!(sim.output()[0..3], [255, 0, 0]);
        let r = route(&mut sim, "GET", "/fixtures/1", "", "");
        let v: Value = serde_json::from_str(&r.body.unwrap()).unwrap();
        assert_eq!(v["values"], json!([10, 20, 30]), "the API reads the manual values");

        route(&mut sim, "POST", "/blackout", "", "");
        assert_eq!(sim.mode.mode, LightMode::Manual);
        assert_eq!(sim.output()[0..3], [0, 0, 0]);
    }

    #[test]
    fn beats_only_count_in_beat_mode() {
        let mut sim = Sim::new();
        sim.beat();
        assert_eq!(sim.audio.beats, 0);
        patch(&mut sim, r#"{"mode":"beat"}"#);
        sim.beat();
        sim.audio.level = 40;
        let (_, v) = patch(&mut sim, r#"{"sensitivity":80}"#);
        assert_eq!(v["audio"], json!({"level": 40, "beats": 1}));
    }
}
