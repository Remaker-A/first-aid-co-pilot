import Testing
import Foundation
import FirstAidDomain
import FirstAidKnowledge
@testable import FirstAidRouting

/// L0: the rewrite table and the non-assertive guards.
///
/// Every case here is a transcript the shipped regex table gets wrong, taken from
/// `test/fixtures/paraphrase_corpus.json`. The oracle is
/// `scripts/parity/l0Normalizer.mjs`; where a number or an ordering is asserted, it
/// is asserted because the JS produces the same one.
@Suite("L0 transcript normalisation")
struct TranscriptNormalizerTests {

    let l0 = TranscriptNormalizer.shared

    func normalized(_ text: String) -> String { l0.run(text).normalized }
    func guards(_ text: String) -> [String] { l0.run(text).guardsFired }

    @Test("the rule table loads")
    func tableLoads() {
        #expect(l0.isAvailable, "knowledge/transcript_normalization.json 没打进资源包，跑 scripts/ios/syncSharedAssets.sh")
    }

    // MARK: - Rewrites

    /// Each of these is a live miss: the left side is what a rescuer says, the right
    /// side is the only spelling `src/voice/stt.js` enumerates.
    @Test("colloquial forms are rewritten into the table's vocabulary")
    func rewritesReachTheTable() {
        let cases: [(String, String)] = [
            // 没什么X -> 没有X. The single most common miss in the corpus.
            ("他好像没什么反应", "他好像没有反应"),
            ("俺看着没啥危险", "俺看着没有危险"),
            // Word order: 一点X都没有 -> 没有X.
            ("一点动静都没有", "没有动静"),
            ("一点儿气儿都没有", "没有气"),
            // 看不见 -> 看不到, and the reordering that has to happen first.
            ("胸口一点起伏都看不见", "胸口看不到起伏"),
            // Aspect: 不喘了 / 呼吸停了 are absent in the table entirely.
            ("他不喘了", "他没喘气了"),
            ("呼吸停了", "没有呼吸"),
            ("他一直不喘气", "他一直没喘气"),
            // Wake-up verbs.
            ("怎么弄都醒不了", "怎么弄都不醒"),
            ("叫不应", "叫不醒"),
            // A-not-A adjectives -> the 吗 form the table knows.
            ("这样按对不对啊", "这样按对吗啊"),
            ("我压得深不深", "我压得深吗"),
            // Sentence-final reduplication.
            ("可以了可以了", "可以了"),
            ("接通了接通了", "接通了"),
        ]
        for (input, expected) in cases {
            #expect(normalized(input) == expected, "\(input)")
        }
    }

    /// The A-not-A rule is an adjective whitelist, and the reason is one existing
    /// rule: `ask_can_stop` matches 「能不能停」 literally. Widening the whitelist to
    /// modals would rewrite it to 「能吗停」 and destroy a working intent.
    @Test("A-not-A rewriting never touches modal verbs")
    func aNotARewriteSparesModals() {
        for text in ["能不能停", "可不可以停", "要不要打120", "会不会有事", "用不用叫车"] {
            #expect(normalized(text) == text, "\(text) 被改写了")
        }
    }

    @Test("filler words and the commas they leave behind are stripped")
    func fillersAreStripped() {
        #expect(l0.run("嗯，那个，除颤的东西来了").stripped == "除颤的东西来了")
        #expect(l0.run("呃…我拍了，他，他没醒").stripped == "我拍了，他，他没醒")
    }

    /// Normalising an already-normalised transcript must be a no-op, or the same
    /// utterance would classify differently depending on how many passes it took.
    /// `paraphrasePipelineProbe.mjs` fails the build on any corpus item that breaks
    /// this; the sample here is the fixed-point check in unit form.
    @Test("normalisation is idempotent")
    func normalisationIsIdempotent() {
        for text in [
            "他好像没什么反应", "一点动静都没有", "胸口一点起伏都看不见", "可以了可以了",
            "这样按对不对啊", "呼吸停了", "一点儿气儿都没有", "叫不应",
        ] {
            let once = normalized(text)
            #expect(normalized(once) == once, "\(text) -> \(once)")
        }
    }

    // MARK: - Guards

    @Test("questions, conditions and self-corrections are recognised as non-assertions")
    func guardsFireOnNonAssertions() {
        let cases: [(String, String)] = [
            ("准备好了吗", "interrogative"),
            ("打120要钱吗", "interrogative"),
            ("怎么算没有正常呼吸", "interrogative"),
            ("安全了没有", "interrogative"),
            ("要是没有呼吸我就开始按压吗", "conditional"),
            ("等安全了我再过去", "conditional"),
            ("急救人员到之前我一直按着", "conditional"),
            ("刚才没反应，现在能应了", "temporal_contrast"),
            ("不是不安全，就是人有点多", "double_negation"),
            ("我以为他动了其实没有", "self_correction"),
            ("我忘了打120", "negated_action"),
            ("我还没准备好", "negated_action"),
            ("我怕压断他肋骨", "subjective"),
            ("他旁边那个人没反应过来", "subject_shift"),
        ]
        for (text, expected) in cases {
            #expect(guards(text).contains(expected), "\(text) 期望命中 \(expected)，实得 \(guards(text))")
        }
    }

    /// The single most dangerous false positive this layer could produce.
    ///
    /// 「又」 is the core ROSC marker -- 「他又喘气了」 is how a rescuer reports return
    /// of spontaneous circulation. `temporal_contrast` therefore requires a past
    /// marker *and* a present marker; firing on 「又」 alone would refuse the one
    /// report that must stop compressions.
    @Test("a bare present-tense marker never fires the temporal guard")
    func roscReportsAreNotGuarded() {
        for text in ["他又喘气了", "他又动了", "现在有呼吸了", "又有脉搏了", "他又不动了", "又没气了"] {
            #expect(guards(text).isEmpty, "\(text) 被 \(guards(text)) 挡住了")
        }
    }

    /// 「怎么…都」 and 「咋…都」 are concessive, not interrogative -- and all three of
    /// these are *positive* examples in the S2 answer set. A wh-word pattern without
    /// the negative lookahead would refuse the most typical unresponsive report there
    /// is, which would cost more recall than the whole guard buys back.
    @Test("concessive wh-words are not read as questions")
    func concessiveWhWordsAreNotQuestions() {
        for text in ["怎么喊都没用", "咋叫都不吭声", "怎么弄都醒不了", "他怎么也不醒"] {
            #expect(!guards(text).contains("interrogative"), "\(text) 被当成疑问句")
        }
        // The window is four characters, so a genuine question still fires.
        #expect(guards("怎么按压").contains("interrogative"))
        #expect(guards("怎么算没有正常呼吸").contains("interrogative"))
    }

    /// 「还没」 alone is not enough: it has to be followed by an **action verb**.
    ///
    /// 「火还没灭」 and 「水还没断电」 are assertions -- and what they assert is danger.
    /// A bare `(还没|尚未|还未)` pattern refused both, which is the worst possible
    /// place to lose a sentence: they were the only two pure-guard misses in S1 and
    /// they are the two warnings a rescuer most needs heard.
    @Test("the negated-action guard needs an actual action")
    func negatedActionGuardNeedsAnAction() {
        for text in ["我忘了打120", "我还没准备好", "AED还没拿到", "救护车还没到"] {
            #expect(guards(text).contains("negated_action"), "\(text)")
        }
        for text in ["火还没灭", "水还没断电，先别动他"] {
            #expect(!guards(text).contains("negated_action"), "\(text) 被当成否定动作")
        }
    }

    /// `negated_action` deliberately excludes a bare 「没」. Including it would be the
    /// easy way to catch 「忘了打120」 and would simultaneously discard every real
    /// observation in the protocol.
    @Test("plain negated observations pass every guard")
    func plainObservationsAreNotGuarded() {
        for text in [
            "他没有反应", "他没有呼吸", "没气了", "胸口不动", "一点动静都没有",
            "现场安全", "打通了", "救护车到了", "让旁边人打了", "火还没灭",
        ] {
            #expect(guards(text).isEmpty, "\(text) 被 \(guards(text)) 挡住了")
        }
    }

    /// The ordering contract: guards see the filler-stripped **original**, never the
    /// rewritten text. `呼吸停了吗` normalises to `没有呼吸吗`, and a guard reading
    /// that has already lost nothing -- but `这样按对不对啊` normalises to
    /// `这样按对吗啊`, which *gains* a 吗 the speaker did not put at the end. Running
    /// guards first is what keeps the two independent.
    @Test("guards read the pre-rewrite text")
    func guardsReadPreRewriteText() {
        let result = l0.run("呼吸停了吗")
        #expect(result.guardsFired.contains("interrogative"))
        #expect(result.normalized == "没有呼吸吗")
    }

    @Test("hedging is detected from the shared uncertainty markers")
    func hedgingUsesSharedMarkers() {
        #expect(l0.run("我好像看不太清").hedged)
        #expect(!l0.run("他没有呼吸").hedged)
    }
}
