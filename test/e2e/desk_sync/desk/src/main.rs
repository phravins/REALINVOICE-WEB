//! A billing desk for the desk-sync check: the desktop app's real database and sync
//! worker, driven one step at a time by `../run.exs`.
//!
//! usage: desk-sync-desk <database> <node name> <step> [args...]
//!
//!   cust <mobile> <name> [address]     create a customer
//!   edit-cust <mobile> <name>          rename it, sending no address
//!   item <code> <hsn> <rate>           add or update an item
//!   bill <mobile> <code>               bill one unit on credit
//!   bill-paid <mobile> <code> <amount> bill on credit and take money, in one batch
//!   pay <amount>                       take money against the last bill
//!   resend                             mark everything sent as unsent (a retried batch)
//!   sync                               nothing but a sync
//!   check                              print what this desk holds, without syncing
//!
//! Every step but `check` then runs the real sync worker for `E2E_SYNC_SECS` seconds
//! (default 7), polling every `E2E_POLL_SECS` (default 3): two cycles, four requests, well
//! inside the server's per-desk rate limit (60 a minute) however quickly steps follow
//! each other. The server and credentials come from the environment, never the command
//! line: `E2E_ENDPOINT`, `E2E_TOKEN`, `E2E_SECRET`, and `E2E_SERIES` for the series tag.
//!
//! Each step prints one line of JSON.
use std::sync::{Arc, Mutex};
use std::time::Duration;

use realinvoice_core::models::NewPayment;
use realinvoice_core::{sync, Db, NewCustomer, NewInvoice, NewInvoiceLine, NewItem, SyncConfig};
use serde_json::{json, Map, Value};

fn arg(a: &[String], i: usize) -> String {
    a.get(i)
        .cloned()
        .unwrap_or_else(|| panic!("missing argument {i}"))
}

fn env(name: &str) -> String {
    std::env::var(name).unwrap_or_else(|_| panic!("{name} is not set"))
}

fn bill(db: &mut Db, mobile: &str, code: &str) -> (i64, i64, Value) {
    let customer = db
        .search_customer(mobile)
        .unwrap()
        .expect("customer on this desk");
    let item = db
        .search_item(code)
        .unwrap()
        .into_iter()
        .find(|i| i.item_code == code)
        .expect("item on this desk");
    let invoice = db
        .create_invoice(&NewInvoice {
            customer_id: customer.id,
            date: None,
            payment_type: "credit".into(),
            invoice_discount_type: Default::default(),
            invoice_discount_value: 0.0,
            created_by_user_id: None,
            lines: vec![NewInvoiceLine {
                item_id: item.id,
                qty: 1.0,
                rate: None,
                tax_rate: None,
                discount_type: Default::default(),
                discount_value: 0.0,
            }],
        })
        .expect("invoice");
    let out = json!({ "invoice_no": invoice.invoice_no, "grand_total": invoice.grand_total });
    (invoice.id, customer.id, out)
}

fn pay(db: &mut Db, invoice_id: i64, customer_id: i64, amount: f64) -> Value {
    let recorded = db
        .record_payment(&NewPayment {
            customer_id,
            invoice_id: Some(invoice_id),
            amount,
            payment_method: "cash".into(),
            date: None,
            notes: None,
            created_by_user_id: None,
        })
        .expect("payment");
    json!({ "paid": amount, "balance": recorded.balance })
}

#[tokio::main]
async fn main() {
    let a: Vec<String> = std::env::args().collect();
    let (path, node, step) = (arg(&a, 1), arg(&a, 2), arg(&a, 3));

    if step == "check" {
        println!("{}", check(&path));
        return;
    }

    let (endpoint, token) = (env("E2E_ENDPOINT"), env("E2E_TOKEN"));
    let mut db = Db::open(&path).expect("open");
    db.set_setting("node_id", &node).unwrap();
    db.set_setting(sync::ENDPOINT_KEY, &endpoint).unwrap();
    db.set_setting(sync::TOKEN_KEY, &token).unwrap();
    db.set_setting(sync::SIGNING_SECRET_KEY, &env("E2E_SECRET"))
        .unwrap();
    if let Ok(tag) = std::env::var("E2E_SERIES") {
        db.set_series_tag(&tag).expect("series tag");
    }

    let mut out = Map::new();
    match step.as_str() {
        "cust" => {
            db.create_customer(&NewCustomer {
                name: arg(&a, 5),
                mobile: arg(&a, 4),
                gstin: None,
                place_of_supply: "KA".into(),
                price_list_id: None,
                credit_limit: None,
                address: a.get(6).cloned(),
            })
            .expect("customer");
        }
        "edit-cust" => {
            let held = db.search_customer(&arg(&a, 4)).unwrap().expect("customer");
            db.upsert_customer(&NewCustomer {
                name: arg(&a, 5),
                mobile: held.mobile.clone(),
                gstin: held.gstin.clone(),
                place_of_supply: held.place_of_supply.clone(),
                price_list_id: held.price_list_id,
                credit_limit: held.credit_limit,
                address: None,
            })
            .expect("edit");
        }
        "item" => {
            db.upsert_item(&NewItem {
                item_code: arg(&a, 4),
                description: format!("{} for the sync check", arg(&a, 4)),
                rate: arg(&a, 6).parse().expect("rate"),
                tax_rate: 18.0,
                uom: "NOS".into(),
                custom: false,
                is_stock_tracked: false,
                low_stock_threshold: None,
                barcode: None,
                hsn_sac: Some(arg(&a, 5)),
            })
            .expect("item");
        }
        "bill" => {
            out.insert("billed".into(), bill(&mut db, &arg(&a, 4), &arg(&a, 5)).2);
        }
        "bill-paid" => {
            let (invoice, customer, billed) = bill(&mut db, &arg(&a, 4), &arg(&a, 5));
            out.insert("billed".into(), billed);
            let amount = arg(&a, 6).parse().expect("amount");
            out.insert("payment".into(), pay(&mut db, invoice, customer, amount));
        }
        "pay" => {
            let conn = rusqlite::Connection::open(&path).unwrap();
            let (invoice, customer): (i64, i64) = conn
                .query_row(
                    "SELECT id, customer_id FROM invoices ORDER BY id DESC LIMIT 1",
                    [],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .unwrap();
            let amount = arg(&a, 4).parse().expect("amount");
            out.insert("payment".into(), pay(&mut db, invoice, customer, amount));
        }
        "resend" => {
            let conn = rusqlite::Connection::open(&path).unwrap();
            let n = conn
                .execute("UPDATE sync_queue SET synced_at = NULL", [])
                .unwrap();
            out.insert("resent".into(), json!(n));
        }
        "sync" => {}
        other => panic!("unknown step {other}"),
    }

    let secs = env_secs("E2E_SYNC_SECS", 7);
    let db = Arc::new(Mutex::new(db));
    let config = SyncConfig {
        endpoint,
        node_id: node,
        token,
        poll_interval: Duration::from_secs(env_secs("E2E_POLL_SECS", 3)),
        batch_size: 50,
        max_backoff: Duration::from_secs(2),
    };
    let (handle, worker) = sync::start(db, config);
    let task = tokio::spawn(worker);
    tokio::time::sleep(Duration::from_secs(secs)).await;
    task.abort();

    let s = handle.status();
    out.insert(
        "status".into(),
        json!({
            "pending": s.pending,
            "error": s.last_error,
            "token_rejected": s.token_rejected,
            "pull_refused": s.pull_refused,
            "pull_deferred": s.pull_deferred,
        }),
    );
    println!("{}", Value::Object(out));
}

fn env_secs(name: &str, default: u64) -> u64 {
    std::env::var(name)
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(default)
}

/// Everything the check needs, as JSON: one array of row objects per table.
fn check(path: &str) -> Value {
    let conn = rusqlite::Connection::open(path).unwrap();
    let rows = |sql: &str| -> Value {
        let mut st = conn.prepare(sql).unwrap();
        let names: Vec<String> = st.column_names().iter().map(|n| n.to_string()).collect();
        let found = st
            .query_map([], |r| {
                let mut row = Map::new();
                for (i, name) in names.iter().enumerate() {
                    let value = match r.get_ref(i)? {
                        rusqlite::types::ValueRef::Null => Value::Null,
                        rusqlite::types::ValueRef::Integer(v) => json!(v),
                        rusqlite::types::ValueRef::Real(v) => json!(v),
                        rusqlite::types::ValueRef::Text(t) => {
                            json!(String::from_utf8_lossy(t))
                        }
                        rusqlite::types::ValueRef::Blob(_) => Value::Null,
                    };
                    row.insert(name.clone(), value);
                }
                Ok(Value::Object(row))
            })
            .unwrap()
            .map(|r| r.unwrap())
            .collect();
        Value::Array(found)
    };

    json!({
        "customers": rows("SELECT id, uid, name, mobile, address FROM customers ORDER BY id"),
        "items": rows("SELECT id, uid, item_code, hsn_sac, rate FROM items ORDER BY id"),
        "invoices": rows(
            "SELECT id, uid, invoice_no, grand_total, amount_due, cancelled_at, cancel_reason
               FROM invoices ORDER BY id"
        ),
        "lines": rows(
            "SELECT l.invoice_id, i.item_code, l.hsn_sac
               FROM invoice_lines l JOIN items i ON i.id = l.item_id ORDER BY l.id"
        ),
        "payments": rows("SELECT id, uid, invoice_id, amount FROM payments ORDER BY id"),
        "profile": rows("SELECT legal_name, gstin, state, address FROM company_profile"),
        "tombstones": rows("SELECT table_name, uid FROM deletes ORDER BY id"),
        "aliases": rows("SELECT table_name, alias_uid, canonical_uid FROM uid_aliases"),
    })
}
