package io.github.crashedsystem.agent_bridge.phone

/**
 * Fixed catalog of the 12 phone-control AI tools exposed regardless of Shizuku permission state
 * so LLM system prompts and KV caches are never invalidated when Shizuku toggles.
 * Kept 100% in sync with `termux/broker/phone-mcp.mjs`.
 */
object PhoneToolCatalog {

    data class ToolSpec(
        val name: String,
        val description: String,
        val inputSchema: Map<String, Any>,
    ) {
        fun toJsonMap(): Map<String, Any> = mapOf(
            "name" to name,
            "description" to description,
            "inputSchema" to inputSchema,
        )
    }

    val FIXED_TOOL_NAMES: List<String> = listOf(
        "apps",
        "open",
        "intent",
        "screen",
        "collect",
        "tap",
        "type",
        "scroll",
        "key",
        "run",
        "tap_xy",
        "handoff",
    )

    val TOOLS: List<ToolSpec> = listOf(
        ToolSpec(
            name = "apps",
            description = "List installed launchable Android apps ('App Name · package.name', cached 30s, max 150). Optional query filters by name or package.",
            inputSchema = mapOf(
                "type" to "object",
                "properties" to mapOf(
                    "query" to mapOf("type" to "string", "description" to "Optional substring filter"),
                ),
            ),
        ),
        ToolSpec(
            name = "open",
            description = "Launch an app or URL. With background=true (default, apps only), runs inside an isolated Shizuku virtual display without disturbing the user's main screen and returns the initial compressed screen (b<n>). For URLs, pass background=false.",
            inputSchema = mapOf(
                "type" to "object",
                "properties" to mapOf(
                    "app" to mapOf("type" to "string", "description" to "App package name or display name"),
                    "url" to mapOf("type" to "string", "description" to "URL to open on main screen (requires background=false)"),
                    "background" to mapOf("type" to "boolean", "description" to "Run app in background virtual display (default true)"),
                ),
            ),
        ),
        ToolSpec(
            name = "intent",
            description = "Invoke direct Android system intents instead of clicking UI: alarm, timer, calendar, dial, sms_draft, share, navigate, settings.",
            inputSchema = mapOf(
                "type" to "object",
                "required" to listOf("kind"),
                "properties" to mapOf(
                    "kind" to mapOf(
                        "type" to "string",
                        "enum" to listOf("alarm", "timer", "calendar", "dial", "sms_draft", "share", "navigate", "settings"),
                    ),
                    "hour" to mapOf("type" to "integer", "description" to "Alarm hour 0..23"),
                    "minute" to mapOf("type" to "integer", "description" to "Alarm minute 0..59"),
                    "days" to mapOf("type" to "array", "items" to mapOf("type" to "integer"), "description" to "Repeat days 1=Mon..7=Sun"),
                    "seconds" to mapOf("type" to "integer", "description" to "Timer seconds 1..86400"),
                    "message" to mapOf("type" to "string", "description" to "Alarm/timer label"),
                    "title" to mapOf("type" to "string", "description" to "Calendar event title"),
                    "begin" to mapOf("type" to "string", "description" to "Calendar begin YYYY-MM-DD or YYYY-MM-DDTHH:MM"),
                    "end" to mapOf("type" to "string", "description" to "Calendar end ISO timestamp"),
                    "all_day" to mapOf("type" to "boolean"),
                    "location" to mapOf("type" to "string"),
                    "description" to mapOf("type" to "string"),
                    "number" to mapOf("type" to "string", "description" to "Phone number for dial/sms_draft"),
                    "text" to mapOf("type" to "string", "description" to "Body text for share/sms_draft"),
                    "app" to mapOf("type" to "string", "description" to "Optional target app for share or app_notifications"),
                    "destination" to mapOf("type" to "string", "description" to "Destination name/address for navigate"),
                    "lat" to mapOf("type" to "number"),
                    "lng" to mapOf("type" to "number"),
                    "page" to mapOf("type" to "string", "description" to "Settings page (home, wifi, bluetooth, display, sound, battery, location, storage, nfc, app_notifications, etc.)"),
                ),
            ),
        ),
        ToolSpec(
            name = "screen",
            description = "Read the current compressed UI tree (b<n>). Omit image to auto-attach a screenshot only on POOR_TREE; set image=true to always capture a JPEG and one-time observation token; set detail=true to include @x,y #viewId.",
            inputSchema = mapOf(
                "type" to "object",
                "properties" to mapOf(
                    "background" to mapOf("type" to "boolean", "description" to "Read background virtual display (default true)"),
                    "detail" to mapOf("type" to "boolean", "description" to "Append @x,y #viewId to elements (default false)"),
                    "image" to mapOf("type" to "boolean", "description" to "Explicitly request or suppress JPEG screenshot"),
                ),
            ),
        ),
        ToolSpec(
            name = "collect",
            description = "Auto-scroll a list up to 30 pages collecting deduplicated items (max 16KB) in one call instead of repeated manual scroll calls.",
            inputSchema = mapOf(
                "type" to "object",
                "properties" to mapOf(
                    "screen" to mapOf("type" to "string", "description" to "Current screen snapshot ID (e.g. b1)"),
                    "list" to mapOf("type" to "integer", "description" to "Optional list element index [id]"),
                    "max_pages" to mapOf("type" to "integer", "minimum" to 1, "maximum" to 30, "description" to "Max pages to scroll (default 10)"),
                    "until" to mapOf("type" to "string", "description" to "Optional substring that stops collection early"),
                ),
            ),
        ),
        ToolSpec(
            name = "tap",
            description = "Tap or long-press an element by its [id] or text from current screen snapshot b<n>, verify target in-place, and return the refreshed screen.",
            inputSchema = mapOf(
                "type" to "object",
                "properties" to mapOf(
                    "screen" to mapOf("type" to "string", "description" to "Current screen snapshot ID (e.g. 'b1')"),
                    "id" to mapOf("type" to "integer", "description" to "Element index from the current screen"),
                    "text" to mapOf("type" to "string", "description" to "Exact or partial label fallback when id is omitted"),
                    "long" to mapOf("type" to "boolean", "description" to "Perform long press instead of tap"),
                ),
            ),
        ),
        ToolSpec(
            name = "type",
            description = "Enter text into an input field (single transaction with readback verification) and return the refreshed screen. Password/OTP/payment fields are blocked natively.",
            inputSchema = mapOf(
                "type" to "object",
                "required" to listOf("text"),
                "properties" to mapOf(
                    "screen" to mapOf("type" to "string", "description" to "Current screen snapshot ID"),
                    "id" to mapOf("type" to "integer", "description" to "Optional input element index"),
                    "target_text" to mapOf("type" to "string", "description" to "Optional label fallback for input field"),
                    "text" to mapOf("type" to "string", "description" to "Text to enter (max 500 chars)"),
                    "submit" to mapOf("type" to "boolean", "description" to "Press IME Enter after typing (search inputs auto-allowed; other submits trigger approval)"),
                ),
            ),
        ),
        ToolSpec(
            name = "scroll",
            description = "Scroll the primary list or container [id] in direction up/down/left/right and return the refreshed screen.",
            inputSchema = mapOf(
                "type" to "object",
                "required" to listOf("direction"),
                "properties" to mapOf(
                    "screen" to mapOf("type" to "string", "description" to "Current screen snapshot ID"),
                    "id" to mapOf("type" to "integer", "description" to "Optional scrollable element index"),
                    "text" to mapOf("type" to "string", "description" to "Optional container label fallback"),
                    "direction" to mapOf(
                        "type" to "string",
                        "enum" to listOf("up", "down", "left", "right"),
                    ),
                ),
            ),
        ),
        ToolSpec(
            name = "key",
            description = "Inject a system navigation key (back, home, recents, notifications) on the virtual display and return the refreshed screen.",
            inputSchema = mapOf(
                "type" to "object",
                "required" to listOf("key"),
                "properties" to mapOf(
                    "screen" to mapOf("type" to "string", "description" to "Optional current screen snapshot ID"),
                    "key" to mapOf(
                        "type" to "string",
                        "enum" to listOf("back", "home", "recents", "notifications"),
                    ),
                ),
            ),
        ),
        ToolSpec(
            name = "run",
            description = "Execute up to 30 predictable local UI steps (open/tap/type/scroll/key/wait/collect/read) with numbered {screen,id} or literal {text,role,view_id,desc} selectors and expect assertions (exists/gone/app/changed/text_equals) in one batch to minimize LLM round trips.",
            inputSchema = mapOf(
                "type" to "object",
                "required" to listOf("steps"),
                "properties" to mapOf(
                    "screen" to mapOf("type" to "string", "description" to "Optional starting screen snapshot ID"),
                    "steps" to mapOf(
                        "type" to "array",
                        "maxItems" to 30,
                        "items" to mapOf("type" to "object"),
                        "description" to "Step objects: {do/op, on?, id?, text?, dir?, key?, submit?, until?, expect?, optional?, timeout_ms?}",
                    ),
                ),
            ),
        ),
        ToolSpec(
            name = "tap_xy",
            description = "One-time screenshot pixel coordinate tap/long-press/swipe using exact 0-based image pixel coordinates (W×H as printed by screen(image=true)). Only use when target is missing from element list.",
            inputSchema = mapOf(
                "type" to "object",
                "required" to listOf("observation", "x", "y"),
                "properties" to mapOf(
                    "observation" to mapOf("type" to "string", "description" to "Single-use observation token from screen(image=true)"),
                    "x" to mapOf("type" to "integer", "minimum" to 0, "description" to "Screenshot pixel X coordinate"),
                    "y" to mapOf("type" to "integer", "minimum" to 0, "description" to "Screenshot pixel Y coordinate"),
                    "action" to mapOf("type" to "string", "enum" to listOf("tap", "long", "swipe"), "description" to "Gesture type (default tap)"),
                    "x2" to mapOf("type" to "integer", "minimum" to 0, "description" to "Swipe end pixel X"),
                    "y2" to mapOf("type" to "integer", "minimum" to 0, "description" to "Swipe end pixel Y"),
                    "duration_ms" to mapOf("type" to "integer", "minimum" to 100, "maximum" to 2000, "description" to "Swipe duration in ms (default 400)"),
                ),
            ),
        ),
        ToolSpec(
            name = "handoff",
            description = "Immediately transfer control to the user on the main display (for login, OTP, payment, blocked apps, secure windows, or uncertain states).",
            inputSchema = mapOf(
                "type" to "object",
                "required" to listOf("reason"),
                "properties" to mapOf(
                    "reason" to mapOf("type" to "string", "description" to "Clear explanation of what the user needs to complete"),
                    "app" to mapOf("type" to "string", "description" to "Optional app package to bring to foreground"),
                ),
            ),
        ),
    )

    fun toJsonList(): List<Map<String, Any>> = TOOLS.map { it.toJsonMap() }
}
