package com.example.hanneslauncher

import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.util.concurrent.atomic.AtomicBoolean

/** Each branch has its own response. Only a loop exports its refreshed value. */
internal class SequenceFlow(
    private val stop: AtomicBoolean,
    private val execute: (JSONObject, ((String) -> Unit)?) -> String?,
) {
    private var response: String? = null

    fun run(step: JSONObject, capture: Boolean): String? {
        if (stop.get()) return "Abgebrochen"
        val op = step.optString("op")
        if (op != "ifJson" && op != "whileJson") {
            if (op != "http" || !capture) return execute(step, null)
            response = null
            return execute(step) { response = it }
        }
        val loop = op == "whileJson"
        val limit = step.optInt("limit")
        val steps = step.getJSONArray("steps")
        var count = 0
        while (!stop.get()) {
            val raw = response ?: return "HTTP-Antwort fehlt"
            val matches = try {
                compare(raw, step)
            } catch (_: Exception) {
                return "Ungültige JSON-Antwort, Feld oder Vergleich"
            }
            if (!matches) return null
            if (loop && count++ >= limit.coerceIn(0, 1000)) return "Wiederholungslimit erreicht"
            val child = SequenceFlow(stop, execute)
            val needsResponse = loop || hasConditions(steps)
            for (i in 0 until steps.length()) {
                child.run(steps.getJSONObject(i), needsResponse)?.let { return it }
            }
            if (!loop) return null
            response = child.response ?: return "Schleife braucht eine neue HTTP-Antwort"
        }
        return "Abgebrochen"
    }

    private fun compare(raw: String, step: JSONObject): Boolean {
        val parser = JSONTokener(raw)
        var value: Any = parser.nextValue()
        require(parser.nextClean() == 0.toChar())
        for (key in step.getString("path").split('.')) {
            value = when (value) {
                is JSONObject -> value.get(key)
                is JSONArray -> value.get(key.toInt())
                else -> error("path")
            }
        }
        val text = step.getString("expected")
        val op = step.optString("comparison", "=")
        val order = when (value) {
            is Number -> value.toString().toBigDecimal().compareTo(text.toBigDecimal())
            is Boolean -> value.compareTo(text.toBooleanStrict())
            is String -> value.compareTo(text)
            else -> error("type")
        }
        return when (op) {
            "=" -> order == 0
            "≠" -> order != 0
            else -> {
                require(value is Number)
                when (op) {
                    "<" -> order < 0
                    "≤" -> order <= 0
                    ">" -> order > 0
                    "≥" -> order >= 0
                    else -> error("comparison")
                }
            }
        }
    }

    companion object {
        fun hasConditions(steps: JSONArray) = (0 until steps.length()).any {
            when (steps.optJSONObject(it)?.optString("op")) {
                "ifJson", "whileJson" -> true
                else -> false
            }
        }
    }
}
