package com.firstaid.copilot.live

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class LiveFastIntentRouterTest {
    @Test
    fun noNormalBreathingButtonLabelDoesNotMatchNormalBreathing() {
        assertEquals("no_normal_breathing", inferLiveFastIntent("\u65e0\u6b63\u5e38\u547c\u5438")?.intent)
    }

    @Test
    fun primaryButtonActionsNormalizeToCanonicalIntents() {
        assertEquals("scene_safe", resolvePrimaryButtonIntent("mark_scene_safe"))
        assertEquals("patient_unresponsive", resolvePrimaryButtonIntent("mark_unresponsive"))
        assertEquals("no_normal_breathing", resolvePrimaryButtonIntent("mark_no_normal_breathing"))
        assertEquals("emergency_called", resolvePrimaryButtonIntent("mark_emergency_called"))
        assertEquals("continue_cpr", resolvePrimaryButtonIntent("mark_cpr_ready"))
    }

    @Test
    fun sceneSafetyAndBreathingHintsMatchCommonChinesePhrases() {
        assertEquals("scene_safe", inferLiveFastIntent("现场安全了")?.intent)
        assertEquals("scene_safe", inferLiveFastIntent("确认安全，我已经在患者身旁")?.intent)
        assertEquals("no_normal_breathing", inferLiveFastIntent("他没有正常呼吸")?.intent)
        assertEquals("no_normal_breathing", inferLiveFastIntent("胸口没有起伏")?.intent)
        assertEquals("no_normal_breathing", inferLiveFastIntent("他没气了")?.intent)
        assertEquals("normal_breathing", inferLiveFastIntent("他有正常呼吸")?.intent)
        assertEquals("agonal_breathing", inferLiveFastIntent("只是偶尔点头样呼吸")?.intent)
    }

    @Test
    fun responseCheckAnswersMatchButQuestionsDoNotCreateFacts() {
        assertEquals("patient_unresponsive", inferLiveFastIntent("他没有反应")?.intent)
        assertEquals("patient_unresponsive", inferLiveFastIntent("没反应")?.intent)
        assertEquals("patient_unresponsive", inferLiveFastIntent("还没有反应")?.intent)

        assertNull(inferLiveFastIntent("患者有没有反应"))
        assertNull(inferLiveFastIntent("有没有反应"))
        assertNull(inferLiveFastIntent("是否有反应"))
        assertNull(inferLiveFastIntent("有反应吗"))
    }

    @Test
    fun cprHotQuestionsProduceIntentHintsOnly() {
        val aedQuestion = inferLiveFastIntent("AED 怎么用")
        val aedAlternation = inferLiveFastIntent("AED 和按压怎么交替")
        val aedArrival = inferLiveFastIntent("AED 来了")
        val zhAedArrival = inferLiveFastIntent("自动体外除颤器到了")
        val stop = inferLiveFastIntent("我能不能停")
        val naturalStop = inferLiveFastIntent("我们就一直按吗")
        val quality = inferLiveFastIntent("我爱的对吗")

        assertEquals("ask_aed_help", aedQuestion?.intent)
        assertEquals("ask_aed_cpr_alternation", aedAlternation?.intent)
        assertEquals("aed_available", aedArrival?.intent)
        assertEquals("aed_available", zhAedArrival?.intent)
        assertEquals("ask_can_stop", stop?.intent)
        assertEquals("ask_can_stop", naturalStop?.intent)
        assertEquals("ask_cpr_quality", quality?.intent)
        assertTrue((aedQuestion?.confidence ?: 0.0) > 0.8)
        assertTrue((aedAlternation?.confidence ?: 0.0) > 0.8)
        assertTrue((aedArrival?.confidence ?: 0.0) > 0.8)
        assertTrue((zhAedArrival?.confidence ?: 0.0) > 0.8)
        assertTrue((stop?.confidence ?: 0.0) > 0.8)
        assertTrue((naturalStop?.confidence ?: 0.0) > 0.8)
        assertTrue((quality?.confidence ?: 0.0) > 0.8)
    }

    @Test
    fun cprHotQuestionsCoverNaturalStopAndAedAlternationVariants() {
        assertEquals("ask_can_stop", inferLiveFastIntent("还要继续按吗")?.intent)
        assertEquals("ask_can_stop", inferLiveFastIntent("按到什么时候")?.intent)
        assertEquals("ask_aed_cpr_alternation", inferLiveFastIntent("按压和 AED 怎么配合")?.intent)
        assertEquals("continue_cpr", inferLiveFastIntent("准备好了")?.intent)
        assertEquals("continue_cpr", inferLiveFastIntent("我好了")?.intent)
        assertEquals("continue_cpr", inferLiveFastIntent("准备好了可以开始")?.intent)
        assertEquals("continue_cpr", inferLiveFastIntent("来吧")?.intent)
        assertEquals("continue_cpr", inferLiveFastIntent("开始压吧")?.intent)
        assertEquals("continue_cpr", inferLiveFastIntent("开始吧")?.intent)
        assertEquals("continue_cpr", inferLiveFastIntent("开始胸外按压")?.intent)
        assertEquals("continue_cpr", inferLiveFastIntent("怎么按压")?.intent)
        assertEquals("continue_cpr", inferLiveFastIntent("按压怎么做")?.intent)
        assertEquals("emergency_called", inferLiveFastIntent("已拨打 120")?.intent)
    }

    @Test
    fun emsArrivalPhrasesInclude120Arrived() {
        assertEquals("paramedics_arrived", inferLiveFastIntent("120 到了")?.intent)
        assertEquals("paramedics_arrived", inferLiveFastIntent("救护车到了")?.intent)
        assertEquals("paramedics_arrived", inferLiveFastIntent("医护人员赶到了")?.intent)
    }

    @Test
    fun notYetArrivedEmsPhrasesDoNotBecomeArrivalFacts() {
        assertNull(inferLiveFastIntent("救护车来之前我还需要留意什么？"))
        assertNull(inferLiveFastIntent("急救员还没到我该注意什么？"))
        assertNull(inferLiveFastIntent("120 来以前我还要做什么？"))
    }

    @Test
    fun cleanUnicodeResponseCheckPhrasesAreCovered() {
        assertEquals("patient_unresponsive", inferLiveFastIntent("\u6ca1\u53cd\u5e94")?.intent)
        assertEquals("patient_unresponsive", inferLiveFastIntent("\u6ca1\u6709\u56de\u5e94")?.intent)

        assertNull(inferLiveFastIntent("\u6709\u6ca1\u6709\u53cd\u5e94"))
        assertNull(inferLiveFastIntent("\u6709\u53cd\u5e94\u5417"))
    }

    @Test
    fun blankTranscriptDoesNotInventIntent() {
        assertNull(inferLiveFastIntent(" "))
    }

    /**
     * ROSC (return of spontaneous circulation) must be reachable by voice.
     * LocalAgentTransport.isSignsOfLife consumes signs_of_life/patient_recovered to
     * leave S7 and stop compressions; before these rules existed the router emitted
     * no intent for any of these phrasings, so a rescuer saying "他动了" kept
     * compressing a patient who had regained circulation. Parity with
     * src/voice/stt.js INTENT_RULES.
     */
    @Test
    fun roscPhrasesProduceSignsOfLifeOrRecoveredIntents() {
        val rosc = setOf("signs_of_life", "patient_recovered", "patient_responsive", "normal_breathing")

        // signs_of_life wording
        assertEquals("signs_of_life", inferLiveFastIntent("他动了")?.intent)
        assertEquals("signs_of_life", inferLiveFastIntent("他有呼吸了")?.intent)
        assertEquals("signs_of_life", inferLiveFastIntent("他睁眼了")?.intent)
        assertEquals("signs_of_life", inferLiveFastIntent("有脉搏")?.intent)
        assertEquals("signs_of_life", inferLiveFastIntent("心跳回来了")?.intent)
        assertEquals("signs_of_life", inferLiveFastIntent("在喘气")?.intent)
        assertEquals("signs_of_life", inferLiveFastIntent("会动了")?.intent)
        assertEquals("signs_of_life", inferLiveFastIntent("开始呼吸了")?.intent)

        // patient_recovered wording
        assertEquals("patient_recovered", inferLiveFastIntent("他醒过来了")?.intent)
        assertEquals("patient_recovered", inferLiveFastIntent("恢复意识了")?.intent)
        assertEquals("patient_recovered", inferLiveFastIntent("缓过来了")?.intent)
        assertEquals("patient_recovered", inferLiveFastIntent("活过来了")?.intent)

        // Every one of them must be accepted by the state machine as signs of life.
        for (phrase in listOf("他动了", "他有呼吸了", "有脉搏", "他醒过来了", "恢复意识了")) {
            val intent = inferLiveFastIntent(phrase)?.intent
            assertTrue("$phrase -> $intent is not a ROSC intent", intent in rosc)
        }
    }

    /**
     * Ordering guard: patient_responsive/normal_breathing come first, so phrases they
     * already own must NOT be stolen by the new ROSC rules. "醒了" is a substring of
     * "醒过来了" and "有反应了" is matched by both signs_of_life and patient_responsive.
     */
    @Test
    fun roscRulesDoNotStealPhrasesOwnedByEarlierRules() {
        assertEquals("patient_responsive", inferLiveFastIntent("他醒了")?.intent)
        assertEquals("patient_responsive", inferLiveFastIntent("他有反应了")?.intent)
        assertEquals("normal_breathing", inferLiveFastIntent("他有正常呼吸")?.intent)
        // Still must not fabricate facts from a question.
        assertNull(inferLiveFastIntent("有反应吗"))
    }

    /**
     * Ordering guard with a real safety consequence: "要不要打120" matches BOTH
     * ask_emergency_call and emergency_called. ask_emergency_call must win, otherwise
     * asking whether to call is recorded as having called, and S5 advances to S6 on a
     * question with nobody having dialed.
     */
    @Test
    fun askingWhetherToCallIsNotRecordedAsHavingCalled() {
        assertEquals("ask_emergency_call", inferLiveFastIntent("要不要打120")?.intent)
        assertEquals("ask_emergency_call", inferLiveFastIntent("需不需要打120")?.intent)
        assertEquals("ask_emergency_call", inferLiveFastIntent("120要不要打")?.intent)
        assertEquals("ask_emergency_call", inferLiveFastIntent("急救电话要不要打")?.intent)

        // Actual confirmations still resolve to emergency_called.
        assertEquals("emergency_called", inferLiveFastIntent("我已经打了120")?.intent)
        assertEquals("emergency_called", inferLiveFastIntent("拨打120")?.intent)
        assertEquals("emergency_called", inferLiveFastIntent("120已经接通了")?.intent)
        // "急救电话打通了" matches the |急救电话.*(通|打) alternative that src/voice/stt.js
        // carries but the Kotlin router was missing (caught by conformance case
        // routing_emergency_called_emergency_line_connected). Without it the line is
        // unreachable by voice, so S5 never advances to S6 on this phrasing.
        assertEquals("emergency_called", inferLiveFastIntent("急救电话打通了")?.intent)
    }

    /**
     * A device name plus a question must be answered as the question.
     *
     * `aed_available` matches "<device>...来了" anywhere in the string, so if it
     * sits above the ask-rules it swallows utterances that are really requests to
     * stop or to check compression quality -- the caller hears nothing back. Asking
     * "can I stop" is the moment a bystander is most likely to actually stop, so
     * losing that answer matters more than losing the AED-arrival fact.
     *
     * The rule table is first-match-wins, so this test pins ORDER, not patterns:
     * ask_cpr_quality and ask_can_stop must precede aed_available, matching
     * INTENT_RULES in src/voice/stt.js.
     */
    @Test
    fun deviceNamePlusQuestionIsAnsweredAsQuestion() {
        assertEquals("ask_can_stop", inferLiveFastIntent("AED拿来了能不能停")?.intent)
        assertEquals("ask_can_stop", inferLiveFastIntent("除颤仪来了还要继续按吗")?.intent)
        assertEquals("ask_cpr_quality", inferLiveFastIntent("AED来了我按得对吗")?.intent)

        // A bare arrival notice, with no question, still records the AED fact.
        assertEquals("aed_available", inferLiveFastIntent("AED来了")?.intent)
        assertEquals("aed_available", inferLiveFastIntent("除颤仪拿来了")?.intent)
        assertEquals("aed_available", inferLiveFastIntent("有人把AED拿来了")?.intent)

        // Other AED questions keep their own rules.
        assertEquals("ask_aed_help", inferLiveFastIntent("AED怎么用")?.intent)
        assertEquals(
            "ask_aed_cpr_alternation",
            inferLiveFastIntent("AED和按压怎么交替")?.intent,
        )
    }
}
