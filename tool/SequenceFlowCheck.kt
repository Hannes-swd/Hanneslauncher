package com.example.hanneslauncher

import java.util.concurrent.atomic.AtomicBoolean
import org.json.JSONObject
import org.json.JSONArray

// JVM smoke test with org.json and SequenceFlow.kt. No network or device needed.
fun main() {
    val stop = AtomicBoolean()
    var replies = listOf<String>().iterator()
    val calls = mutableListOf<String>()
    val flow = SequenceFlow(stop) { step, receive ->
        calls.add(step.getString("op"))
        receive?.invoke(replies.next())
        null
    }
    fun run(op: String, path: String = "pc_online", expected: String = "false",
            comparison: String = "="): String? {
        val actions = if (op == "whileJson") listOf("wait", "http") else listOf("wake")
        return flow.run(JSONObject().put("op", op).put("path", path)
            .put("expected", expected).put("comparison", comparison).put("limit", 2)
            .put("steps", JSONArray(actions.map { JSONObject().put("op", it) })), true)
    }
    val off = """{"pc_online":false}"""
    val on = """{"pc_online":true}"""
    replies = listOf(on, off, off, on, off, off, off, """{"current":{"code":0,"temp":4.5}}""").iterator()
    repeat(2) {
        check(run("http") == null && run("ifJson") == null && run("whileJson") == null)
    }
    check(calls == listOf("http", "http", "wake", "wait", "http", "wait", "http"))
    check(run("http") == null && run("whileJson") == "Wiederholungslimit erreicht")
    check(run("http") == null && run("ifJson") != null)
    calls.clear()
    check(run("ifJson", "current.code", "0") == null)
    check(run("ifJson", "current.temp", "5", "<") == null)
    check(run("ifJson", "current.temp", "5", "≥") == null)
    check(calls == listOf("wake", "wake"))
    stop.set(true)
    check(run("ifJson") == "Abgebrochen")
    println("SequenceFlow checks passed")
}
