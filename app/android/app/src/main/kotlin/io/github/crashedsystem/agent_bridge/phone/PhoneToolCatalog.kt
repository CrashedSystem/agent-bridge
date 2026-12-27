package io.github.crashedsystem.agent_bridge.phone

/**
 * Fixed catalog of the 10 phone-control AI tools exposed regardless of Shizuku permission state
 * so LLM system prompts and KV caches are never invalidated when Shizuku toggles.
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
        "screen",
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
            description = "List installed launchable Android apps ('App Name · package.name'). Optional query filters by name or package.",
            inputSchema = mapOf(
                "type" to "object",
                "properties" to mapOf(
                    "query" to mapOf("type" to "string", "description" to "Optional substring filter"),
                ),
            ),
        ),
        ToolSpec(
            name = "open",
            description = "Launch an app or URL. Set background=true to run on an isolated Shizuku virtual display without disturbing the user's main screen, and return the initial compressed screen (b<n>).",
            inputSchema = mapOf(
                "type" to "object",
                "properties" to mapOf(
                    "app" to mapOf("type" to "string", "description" to "App package name or display name"),
                    "url" to mapOf("type" to "string", "description" to "Optional URL to open"),
                    "background" to mapOf("type" to "boolean", "description" to "Run in background virtual display (default true)"),
                ),
            ),
        ),
        ToolSpec(
            name = "screen",
            description = "Read the current compressed UI tree (b<n>). Set image=true to also attach an ImageReader JPEG screenshot (required before tap_xy).",
            inputSchema = mapOf(
                "type" to "object",
                "properties" to mapOf(
                    "background" to mapOf("type" to "boolean", "description" to "Read background virtual display (default true)"),
                    "detail" to mapOf("type" to "boolean", "description" to "Include extra layout details when available"),
                    "image" to mapOf("type" to "boolean", "description" to "Attach JPEG screenshot and return one-time observation token"),
                ),
            ),
        ),
        ToolSpec(
            name = "tap",
            description = "Tap or long-press an element by its [id] or text from the current screen snapshot b<n>, then return the refreshed screen.",
            inputSchema = mapOf(
                "type" to "object",
                "required" to listOf("screen"),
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
            description = "Enter text into an input field (optionally focusing element [id] first). Password, OTP, and payment fields are blocked natively by SafetyGate.",
            inputSchema = mapOf(
                "type" to "object",
                "required" to listOf("screen", "text"),
                "properties" to mapOf(
                    "screen" to mapOf("type" to "string", "description" to "Current screen snapshot ID"),
                    "id" to mapOf("type" to "integer", "description" to "Optional input element index to focus first"),
                    "text" to mapOf("type" to "string", "description" to "Text to enter"),
                    "submit" to mapOf("type" to "boolean", "description" to "Press Enter/Search after typing (triggers SafetyGate approval)"),
                ),
            ),
        ),
        ToolSpec(
            name = "scroll",
            description = "Scroll the screen or a scrollable container [id] in direction up/down/left/right and return the refreshed screen.",
            inputSchema = mapOf(
                "type" to "object",
                "required" to listOf("screen", "direction"),
                "properties" to mapOf(
                    "screen" to mapOf("type" to "string", "description" to "Current screen snapshot ID"),
                    "id" to mapOf("type" to "integer", "description" to "Optional scrollable element index"),
                    "direction" to mapOf(
                        "type" to "string",
                        "enum" to listOf("up", "down", "left", "right"),
                        "description" to "Scroll direction",
                    ),
                ),
            ),
        ),
        ToolSpec(
            name = "key",
            description = "Inject a system navigation key (back, home, recents) on the virtual display and return the refreshed screen.",
            inputSchema = mapOf(
                "type" to "object",
                "required" to listOf("screen", "key"),
                "properties" to mapOf(
                    "screen" to mapOf("type" to "string", "description" to "Current screen snapshot ID"),
                    "key" to mapOf(
                        "type" to "string",
                        "enum" to listOf("back", "home", "recents"),
                        "description" to "System key name",
                    ),
                ),
            ),
        ),
        ToolSpec(
            name = "run",
            description = "Execute up to 30 predictable local UI steps (tap/type/scroll/key/wait) with optional expect assertions (exists/gone/changed) in a single batch.",
            inputSchema = mapOf(
                "type" to "object",
                "required" to listOf("screen", "steps"),
                "properties" to mapOf(
                    "screen" to mapOf("type" to "string", "description" to "Starting screen snapshot ID"),
                    "steps" to mapOf(
                        "type" to "array",
                        "maxItems" to 30,
                        "items" to mapOf("type" to "object"),
                        "description" to "Ordered list of step objects ({op, id?, text?, direction?, key?, submit?, expect?})",
                    ),
                ),
            ),
        ),
        ToolSpec(
            name = "tap_xy",
            description = "One-time pixel coordinate tap/long-press/swipe using a recent observation token from screen(image=true). Only use when the target is missing from the element list.",
            inputSchema = mapOf(
                "type" to "object",
                "required" to listOf("observation", "x", "y"),
                "properties" to mapOf(
                    "observation" to mapOf("type" to "string", "description" to "Single-use observation token from screen(image=true)"),
                    "x" to mapOf("type" to "number", "description" to "Target X coordinate"),
                    "y" to mapOf("type" to "number", "description" to "Target Y coordinate"),
                    "action" to mapOf("type" to "string", "enum" to listOf("tap", "long", "swipe"), "description" to "Action type (default tap)"),
                    "x2" to mapOf("type" to "number", "description" to "Swipe end X coordinate"),
                    "y2" to mapOf("type" to "number", "description" to "Swipe end Y coordinate"),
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
                ),
            ),
        ),
    )

    fun toJsonList(): List<Map<String, Any>> = TOOLS.map { it.toJsonMap() }
}
