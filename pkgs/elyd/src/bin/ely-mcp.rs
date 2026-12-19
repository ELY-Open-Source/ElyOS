//! ely-mcp: elyd's interfaces as an MCP server on stdio (docs/elyd.md section 7). An MCP client starts it, so elyd grants it the scopes of the client's application ID. It ends when stdin closes. It never logs a tool's arguments or results.
use std::process::ExitCode;
use std::sync::Arc;

use futures::StreamExt;
use log::{error, info, warn};
use rmcp::model::{
    CallToolRequestParams, CallToolResponse, CallToolResult, ContentBlock, Implementation,
    JsonObject, ListToolsResult, PaginatedRequestParams, ServerCapabilities, ServerConfig, Tool,
};
use rmcp::service::RequestContext;
use rmcp::{ErrorData, RoleServer, ServerHandler, ServiceExt};
use serde::Deserialize;
use serde::de::DeserializeOwned;
use serde_json::{Value, json};

/// A memory as `Memory.Search` gives it: `(id, scope, kind, text, updated_at)`.
type Hit = (u64, String, String, String, i64);
/// An intent as `Intents.List` gives it: `(id, title, status, detail, due, created_at)`.
type Intent = (u64, String, String, String, i64, i64);
/// A Skill as `Skills.List` gives it: `(name, layer, state, first_run_confirmed, system)`.
type Skill = (String, String, String, bool, bool);

#[zbus::proxy(
    interface = "org.elyos.Ely.Memory",
    default_service = "org.elyos.Ely",
    default_path = "/org/elyos/Ely"
)]
trait Memory {
    fn add(&self, scope: &str, kind: &str, text: &str) -> zbus::Result<u64>;
    fn search(&self, query: &str, scopes: &[&str], limit: u32) -> zbus::Result<Vec<Hit>>;
    fn edit(&self, id: u64, text: &str) -> zbus::Result<()>;
    fn forget(&self, id: u64) -> zbus::Result<()>;
}

#[zbus::proxy(
    interface = "org.elyos.Ely.Intents",
    default_service = "org.elyos.Ely",
    default_path = "/org/elyos/Ely"
)]
trait Intents {
    fn list(&self, statuses: &[&str]) -> zbus::Result<Vec<Intent>>;
    fn add(&self, title: &str, detail: &str, due: i64, parent: u64) -> zbus::Result<u64>;
    fn update(&self, id: u64, title: &str, detail: &str, due: i64) -> zbus::Result<()>;
    fn set_status(&self, id: u64, status: &str) -> zbus::Result<()>;
    #[zbus(property)]
    fn current(&self) -> zbus::Result<u64>;
}

#[zbus::proxy(
    interface = "org.elyos.Ely.Skills",
    default_service = "org.elyos.Ely",
    default_path = "/org/elyos/Ely"
)]
trait Skills {
    fn list(&self) -> zbus::Result<Vec<Skill>>;
    fn run(&self, name: &str, input: &str, cwd: &str) -> zbus::Result<String>;
    #[zbus(signal)]
    fn run_finished(&self, run: &str, exit: i32, output: &str) -> zbus::Result<()>;
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct MemorySearch {
    query: String,
    #[serde(default)]
    scopes: Vec<String>,
    limit: u32,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct MemoryAdd {
    scope: String,
    kind: String,
    text: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct MemoryEdit {
    id: u64,
    text: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ById {
    id: u64,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct IntentsList {
    #[serde(default)]
    statuses: Vec<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct IntentAdd {
    title: String,
    #[serde(default)]
    detail: String,
    #[serde(default)]
    due: i64,
    #[serde(default)]
    parent: u64,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct IntentUpdate {
    id: u64,
    title: String,
    detail: String,
    due: i64,
    status: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct NoArguments {}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct SkillRun {
    name: String,
    input: Vec<String>,
    cwd: String,
}

struct Ely {
    memory: MemoryProxy<'static>,
    intents: IntentsProxy<'static>,
    skills: SkillsProxy<'static>,
    tools: Vec<Tool>,
}

fn tool(name: &'static str, description: &'static str, schema: Arc<JsonObject>) -> Tool {
    Tool::new(name, description, schema)
}

fn object(properties: Value, required: &[&str]) -> Arc<JsonObject> {
    let mut schema = JsonObject::new();
    schema.insert("type".into(), json!("object"));
    schema.insert("properties".into(), properties);
    schema.insert("required".into(), json!(required));
    schema.insert("additionalProperties".into(), json!(false));
    Arc::new(schema)
}

/// docs/elyd.md section 7, with the arguments of TASKS.md D69 (2).
fn tools() -> Vec<Tool> {
    let id = json!({"type": "integer", "minimum": 0});
    let text = json!({"type": "string"});
    let strings = json!({"type": "array", "items": {"type": "string"}});
    vec![
        tool(
            "memory_search",
            "Search the owner's memories (Memory.Search); scopes empty means every category the caller may read, limit is 1 to 100.",
            object(
                json!({"query": text, "scopes": strings, "limit": {"type": "integer", "minimum": 1, "maximum": 100}}),
                &["query", "limit"],
            ),
        ),
        tool(
            "memory_add",
            "Add a memory to a category (Memory.Add); kind is fact, preference, person or project.",
            object(
                json!({"scope": text, "kind": {"enum": ["fact", "preference", "person", "project"]}, "text": text}),
                &["scope", "kind", "text"],
            ),
        ),
        tool(
            "memory_edit",
            "Replace a memory's text (Memory.Edit).",
            object(json!({"id": id, "text": text}), &["id", "text"]),
        ),
        tool(
            "memory_forget",
            "Delete a memory (Memory.Forget).",
            object(json!({"id": id}), &["id"]),
        ),
        tool(
            "intents_list",
            "List the owner's intents (Intents.List); statuses empty means all, otherwise open, doing, done or dropped.",
            object(
                json!({"statuses": {"type": "array", "items": {"enum": ["open", "doing", "done", "dropped"]}}}),
                &[],
            ),
        ),
        tool(
            "intents_current",
            "The ID of the intent under way, 0 for none (Intents.Current).",
            object(json!({}), &[]),
        ),
        tool(
            "intent_add",
            "Add an open intent (Intents.Add); due is Unix milliseconds, 0 for none; parent 0 for none.",
            object(
                json!({"title": text, "detail": text, "due": {"type": "integer", "minimum": 0}, "parent": id}),
                &["title"],
            ),
        ),
        tool(
            "intent_update",
            "Rewrite an intent's title, detail and due (Intents.Update), then set its status if given (Intents.SetStatus); doing makes it the current intent.",
            object(
                json!({"id": id, "title": text, "detail": text, "due": {"type": "integer", "minimum": 0}, "status": {"enum": ["open", "doing", "done", "dropped"]}}),
                &["id", "title", "detail", "due"],
            ),
        ),
        tool(
            "skills_list",
            "List the Skills the caller may run (Skills.List).",
            object(json!({}), &[]),
        ),
        tool(
            "skill_run",
            "Run one command of a Skill in its sandbox and wait for it to end (Skills.Run): input is the command line, its first item a program of the Skill's manifest or a path under its scripts/; cwd is an absolute directory.",
            object(
                json!({"name": text, "input": strings, "cwd": text}),
                &["name", "input", "cwd"],
            ),
        ),
    ]
}

fn arguments<T: DeserializeOwned>(arguments: Option<JsonObject>) -> Result<T, ErrorData> {
    serde_json::from_value(Value::Object(arguments.unwrap_or_default()))
        .map_err(|e| ErrorData::invalid_params(e.to_string(), None))
}

impl Ely {
    async fn call(
        &self,
        name: &str,
        given: Option<JsonObject>,
    ) -> Result<zbus::Result<Value>, ErrorData> {
        Ok(match name {
            "memory_search" => {
                let a: MemorySearch = arguments(given)?;
                let scopes: Vec<&str> = a.scopes.iter().map(String::as_str).collect();
                self.memory.search(&a.query, &scopes, a.limit).await.map(|hits| {
                    let hits: Vec<Value> = hits
                        .into_iter()
                        .map(|(id, scope, kind, text, updated_at)| json!({"id": id, "scope": scope, "kind": kind, "text": text, "updatedAt": updated_at}))
                        .collect();
                    json!({"hits": hits})
                })
            }
            "memory_add" => {
                let a: MemoryAdd = arguments(given)?;
                self.memory
                    .add(&a.scope, &a.kind, &a.text)
                    .await
                    .map(|id| json!({"id": id}))
            }
            "memory_edit" => {
                let a: MemoryEdit = arguments(given)?;
                self.memory.edit(a.id, &a.text).await.map(|()| json!({}))
            }
            "memory_forget" => {
                let a: ById = arguments(given)?;
                self.memory.forget(a.id).await.map(|()| json!({}))
            }
            "intents_list" => {
                let a: IntentsList = arguments(given)?;
                let statuses: Vec<&str> = a.statuses.iter().map(String::as_str).collect();
                self.intents.list(&statuses).await.map(|intents| {
                    let intents: Vec<Value> = intents
                        .into_iter()
                        .map(|(id, title, status, detail, due, created_at)| json!({"id": id, "title": title, "status": status, "detail": detail, "due": due, "createdAt": created_at}))
                        .collect();
                    json!({"intents": intents})
                })
            }
            "intents_current" => {
                let NoArguments {} = arguments(given)?;
                self.intents.current().await.map(|id| json!({"id": id}))
            }
            "intent_add" => {
                let a: IntentAdd = arguments(given)?;
                self.intents
                    .add(&a.title, &a.detail, a.due, a.parent)
                    .await
                    .map(|id| json!({"id": id}))
            }
            "intent_update" => {
                let a: IntentUpdate = arguments(given)?;
                match self.intents.update(a.id, &a.title, &a.detail, a.due).await {
                    Ok(()) => match a.status {
                        Some(status) => self
                            .intents
                            .set_status(a.id, &status)
                            .await
                            .map(|()| json!({})),
                        None => Ok(json!({})),
                    },
                    Err(e) => Err(e),
                }
            }
            "skills_list" => {
                let NoArguments {} = arguments(given)?;
                self.skills.list().await.map(|skills| {
                    let skills: Vec<Value> = skills
                        .into_iter()
                        .map(|(name, layer, state, first_run_confirmed, system)| json!({"name": name, "layer": layer, "state": state, "firstRunConfirmed": first_run_confirmed, "system": system}))
                        .collect();
                    json!({"skills": skills})
                })
            }
            "skill_run" => {
                let a: SkillRun = arguments(given)?;
                return self.run(a).await;
            }
            _ => return Err(ErrorData::invalid_params(format!("no tool {name}"), None)),
        })
    }

    /// `RunFinished` may come before `Run`'s reply (docs/elyd.md section 3), so the subscription comes first.
    async fn run(&self, a: SkillRun) -> Result<zbus::Result<Value>, ErrorData> {
        let input = json!(a.input).to_string();
        let mut finished = self.skills.receive_run_finished().await.map_err(|e| {
            ErrorData::internal_error(format!("subscribing to RunFinished: {e}"), None)
        })?;
        let run = match self.skills.run(&a.name, &input, &a.cwd).await {
            Ok(run) => run,
            Err(e) => return Ok(Err(e)),
        };
        info!("ely-mcp: waiting for the run {run}");
        while let Some(signal) = finished.next().await {
            let signal = signal.args().map_err(|e| {
                ErrorData::internal_error(format!("reading RunFinished: {e}"), None)
            })?;
            if signal.run == run {
                return Ok(Ok(
                    json!({"run": run, "exit": signal.exit, "output": signal.output}),
                ));
            }
        }
        Err(ErrorData::internal_error(
            format!("the bus closed before the run {run} finished"),
            None,
        ))
    }
}

impl ServerHandler for Ely {
    fn get_info(&self) -> ServerConfig {
        ServerConfig::new(ServerCapabilities::builder().enable_tools().build())
            .with_server_info(Implementation::new("ely", env!("CARGO_PKG_VERSION")))
    }

    async fn list_tools(
        &self,
        _request: Option<PaginatedRequestParams>,
        _context: RequestContext<RoleServer>,
    ) -> Result<ListToolsResult, ErrorData> {
        Ok(ListToolsResult::with_all_items(self.tools.clone()))
    }

    async fn call_tool(
        &self,
        request: CallToolRequestParams,
        _context: RequestContext<RoleServer>,
    ) -> Result<CallToolResponse, ErrorData> {
        let called = self.call(&request.name, request.arguments).await;
        match &called {
            Err(e) => warn!("ely-mcp: {} refused: {}", request.name, e.message),
            Ok(Err(zbus::Error::MethodError(name, _, _))) => {
                warn!("ely-mcp: {} failed: {name}", request.name)
            }
            Ok(Err(e)) => error!("ely-mcp: {} failed: {e}", request.name),
            Ok(Ok(_)) => info!("ely-mcp: {} done", request.name),
        }
        Ok(match called? {
            Ok(value) => CallToolResult::structured(value),
            Err(zbus::Error::MethodError(name, message, _)) => {
                CallToolResult::error(vec![ContentBlock::text(format!(
                    "{name}: {}",
                    message.unwrap_or_default()
                ))])
            }
            Err(e) => return Err(ErrorData::internal_error(e.to_string(), None)),
        }
        .into())
    }
}

type Failure = Box<dyn std::error::Error>;

fn main() -> ExitCode {
    env_logger::Builder::from_env(env_logger::Env::default().default_filter_or("info")).init();
    let runtime = match tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
    {
        Ok(runtime) => runtime,
        Err(e) => {
            error!("ely-mcp: no runtime: {e}");
            return ExitCode::FAILURE;
        }
    };
    match runtime.block_on(serve()) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            error!("ely-mcp: {e}");
            ExitCode::FAILURE
        }
    }
}

async fn serve() -> Result<(), Failure> {
    let connection = zbus::Connection::system().await?;
    let ely = Ely {
        memory: MemoryProxy::new(&connection).await?,
        intents: IntentsProxy::builder(&connection)
            .cache_properties(zbus::proxy::CacheProperties::No)
            .build()
            .await?,
        skills: SkillsProxy::new(&connection).await?,
        tools: tools(),
    };
    info!("ely-mcp: serving {} tools", ely.tools.len());
    let quit = ely.serve(rmcp::transport::stdio()).await?.waiting().await?;
    info!("ely-mcp: the client closed the connection ({quit:?})");
    Ok(())
}
