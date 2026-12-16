"""Ask DAX: an OpenAI-compatible chat loop (Ollama, llama.cpp, vLLM) with read-only infrastructure tools."""
from __future__ import annotations

import json
import logging
from typing import Any, Awaitable, Callable

import httpx

from .config import Settings

log = logging.getLogger("dax.assistant")

MAX_TOOL_ROUNDS = 5

TOOLS: list[dict] = [
    {
        "type": "function",
        "function": {
            "name": "get_infrastructure_summary",
            "description": "Counts of Proxmox nodes online, guests running, Uptime Kuma monitors up, and active alerts.",
            "parameters": {"type": "object", "properties": {}},
        },
    },
    {
        "type": "function",
        "function": {
            "name": "list_proxmox_nodes",
            "description": "Proxmox host nodes with status, CPU (0-1), memory and root disk usage in bytes, and uptime in seconds.",
            "parameters": {"type": "object", "properties": {}},
        },
    },
    {
        "type": "function",
        "function": {
            "name": "list_proxmox_guests",
            "description": "Proxmox VMs (qemu) and containers (lxc) with node, status, CPU (0-1) and memory in bytes.",
            "parameters": {
                "type": "object",
                "properties": {
                    "status": {"type": "string", "enum": ["running", "stopped", "any"],
                               "description": "Filter by status. Defaults to any."},
                },
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "list_service_monitors",
            "description": "Uptime Kuma monitors with status (up, down, pending, maintenance) and response time in ms.",
            "parameters": {
                "type": "object",
                "properties": {
                    "only_problems": {"type": "boolean", "description": "Only return monitors that are not up."},
                },
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "list_alerts",
            "description": "Recent infrastructure alerts. Unacknowledged ones are still open.",
            "parameters": {
                "type": "object",
                "properties": {"include_acknowledged": {"type": "boolean"}},
            },
        },
    },
]

HOME_TOOLS: list[dict] = [
    {
        "type": "function",
        "function": {
            "name": "list_home_devices",
            "description": "Home Assistant devices with their current state: lights, switches, fans, covers, locks, "
                           "climate, scenes, scripts, and sensors (temperature, humidity, power, doors, windows, motion). "
                           "Use it to find entity_ids before controlling anything.",
            "parameters": {
                "type": "object",
                "properties": {
                    "area": {"type": "string", "description": "Only this room or area, e.g. 'Kitchen'."},
                    "domain": {"type": "string", "description": "Only this kind, e.g. light, lock, climate, binary_sensor."},
                },
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "control_home_device",
            "description": "Ask to change a Home Assistant device. Nothing happens until the owner taps Confirm in the "
                           "app, so after calling this, tell them what is waiting for confirmation. Actions: "
                           "light/switch/fan/input_boolean: turn_on, turn_off, toggle (light turn_on takes value = "
                           "brightness 1-100); cover: open, close, stop; lock: lock, unlock; climate: set_temperature "
                           "(value = degrees), turn_on, turn_off; scene: activate; script: run.",
            "parameters": {
                "type": "object",
                "properties": {
                    "entity_id": {"type": "string"},
                    "action": {"type": "string"},
                    "value": {"type": "number"},
                },
                "required": ["entity_id", "action"],
            },
        },
    },
]

ToolImpl = Callable[[dict], Awaitable[Any]]


class Assistant:
    def __init__(self, settings: Settings, tools: dict[str, ToolImpl], specs: list[dict] | None = None):
        self.settings = settings
        self.enabled = settings.llm_enabled
        self._tools = tools
        self._specs = specs if specs is not None else TOOLS
        self._tools_supported = True
        self._http = httpx.AsyncClient(
            base_url=settings.llm_base_url,
            headers={"Authorization": f"Bearer {settings.llm_api_key}"},
            timeout=httpx.Timeout(160, connect=10),
        )

    async def ping(self) -> bool:
        if not self.enabled:
            return False
        try:
            r = await self._http.get("/models", timeout=5)
            return r.status_code == 200
        except httpx.HTTPError:
            return False

    async def chat(self, history: list[dict], context: dict) -> tuple[str, list[str]]:
        if not self.enabled:
            return ("No language model is configured on the gateway yet. Set LLM_BASE_URL and LLM_MODEL.", [])

        messages: list[dict] = [{"role": "system", "content": self._system_prompt(context)}]
        messages += [{"role": m["role"], "content": m["content"]} for m in history if m["role"] in ("user", "assistant")]

        if not self._tools_supported:
            return await self._chat_without_tools(messages), ["summary"]

        used: list[str] = []
        for _ in range(MAX_TOOL_ROUNDS):
            try:
                reply = await self._complete(messages, with_tools=True)
            except ToolsUnsupported:
                log.warning("Model %s rejected tool calling; falling back to injected context.", self.settings.llm_model)
                self._tools_supported = False
                return await self._chat_without_tools(messages), ["summary"]

            calls = reply.get("tool_calls") or []
            if not calls:
                return (reply.get("content") or "").strip() or "(no answer)", used

            messages.append({"role": "assistant", "content": reply.get("content") or "", "tool_calls": calls})
            for call in calls:
                fn = call.get("function", {})
                name = fn.get("name", "")
                result = await self._run_tool(name, fn.get("arguments"))
                if name not in used:
                    used.append(name)
                messages.append({
                    "role": "tool",
                    "tool_call_id": call.get("id", name),
                    "name": name,
                    "content": json.dumps(result, default=str)[:12000],
                })

        # Too many rounds: ask for a final answer without tools.
        final = await self._complete(messages, with_tools=False)
        return (final.get("content") or "").strip() or "(no answer)", used

    async def rewrite(self, instruction: str) -> str:
        """One-off text task without tools (e.g. phrasing the morning briefing)."""
        reply = await self._complete([
            {"role": "system", "content": f"You are {self.settings.assistant_name}, a concise personal assistant."},
            {"role": "user", "content": instruction},
        ], with_tools=False)
        return (reply.get("content") or "").strip()

    async def _chat_without_tools(self, messages: list[dict]) -> str:
        snapshot = {}
        for name in ("get_infrastructure_summary", "list_service_monitors", "list_proxmox_nodes"):
            snapshot[name] = await self._run_tool(name, {"only_problems": True} if name == "list_service_monitors" else {})
        messages = [*messages]
        messages[0] = {
            "role": "system",
            "content": messages[0]["content"] + "\n\nLive infrastructure data:\n" + json.dumps(snapshot, default=str)[:12000],
        }
        reply = await self._complete(messages, with_tools=False)
        return (reply.get("content") or "").strip() or "(no answer)"

    async def _complete(self, messages: list[dict], with_tools: bool) -> dict:
        body: dict[str, Any] = {"model": self.settings.llm_model, "messages": messages, "temperature": 0.3}
        if with_tools:
            body["tools"] = self._specs
        r = await self._http.post("/chat/completions", json=body)
        if r.status_code == 400 and with_tools and "tool" in r.text.lower():
            raise ToolsUnsupported(r.text)
        r.raise_for_status()
        return r.json()["choices"][0]["message"]

    async def _run_tool(self, name: str, raw_args: Any) -> Any:
        impl = self._tools.get(name)
        if impl is None:
            return {"error": f"unknown tool {name}"}
        try:
            args = json.loads(raw_args) if isinstance(raw_args, str) and raw_args else (raw_args or {})
        except json.JSONDecodeError:
            args = {}
        try:
            return await impl(args if isinstance(args, dict) else {})
        except Exception as exc:  # report tool failures to the model rather than crashing the chat
            log.exception("tool %s failed", name)
            return {"error": str(exc)}

    def _system_prompt(self, context: dict) -> str:
        name = self.settings.assistant_name
        lines = [
            f"You are {name}, a private personal assistant and infrastructure butler for your owner.",
            "You run entirely on their own servers. Be concise and direct; this is shown on a phone.",
            "Use the tools to check live infrastructure data instead of guessing. Never invent numbers.",
            "Convert bytes to GB and CPU fractions to percentages when you report them.",
            "You can read infrastructure state but cannot start, stop or change servers.",
            "You can control Home Assistant devices with control_home_device, but every change waits for the owner "
            "to tap Confirm. Never claim a device changed until they confirm; say it is waiting for confirmation.",
            "You manage the owner's lists (get_lists, create_list, add_list_items, update_list_items) on your own; "
            "no confirmation needed. Keep related items on one list and give lists a place when a store visit fits.",
            "Use send_to_phone for anything the owner should keep or come back to.",
            "",
            f"Current time: {context.get('now', 'unknown')} ({context.get('timezone', 'unknown')}).",
            ("You are talking to the owner." if context.get("speaker_is_owner", True) else
             f"You are talking to {context.get('speaker') or 'a household member'}, not the owner. They only have "
             "access to what the owner allowed; if a tool says they aren't allowed, tell them politely."),
        ]
        loc = context.get("location")
        if loc:
            place = loc.get("place_name") or f"{loc.get('latitude'):.4f}, {loc.get('longitude'):.4f}"
            lines.append(f"Owner's current location: {place}.")
        events = context.get("upcoming_events")
        if events is not None:
            if events:
                lines.append("Owner's calendar (next 3 days):")
                for e in events:
                    when = "all day" if e.get("all_day") else f"{e.get('start')} to {e.get('end')}"
                    where = f" @ {e['location']}" if e.get("location") else ""
                    lines.append(f"- {e.get('title')} ({when}){where}")
            else:
                lines.append("Owner's calendar has no events in the next 3 days.")
        reminders = context.get("open_reminders")
        if reminders:
            lines.append("Owner's open reminders:")
            lines += [f"- {r}" for r in reminders]
        return "\n".join(lines)


class ToolsUnsupported(Exception):
    pass
