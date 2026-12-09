// GENERATED -- do not hand-edit the pattern literals below.
//
// Every pattern here is transcribed mechanically from the shipping source of
// truth: the `INTENT_RULES` array and standalone guards in src/voice/stt.js and
// src/voice/intentResolver.js, and the `RuleBasedBreathingNluClassifier`
// companion object in EdgeTinyNluResolver.kt.
//
// CJK is written as \u{XXXX} rather than literal characters, matching what
// LiveFastIntentRouter.kt already does. src/gemma/responseParser.js carries a
// CORRUPT_TEXT_PATTERN guard because mojibake has reached this repo before; a
// pattern table that silently loses a character stops matching "\u{6CA1}\u{6709}\u{547C}\u{5438}"
// and CPR never starts. Escapes survive any re-encoding of the file. The readable
// form is preserved in the doc comment above each literal for side-by-side review.

/// Raw pattern strings. Compiled once in `CompiledPatterns`.
enum RoutingPatternSource {

    // MARK: - stt.js INTENT_RULES

    /// JS/Kotlin source form: `(unsafe|danger|不安全|不可以靠近|不能靠近|别靠近|不要靠近|不要接近|(?:现场|周围|环境|这里|附近)(?:有|存在|很|比较)?危险|(?:^|[，。,.！!\s])有危险(?:物|品)?|存在危险|有触电|有火|有车流|有泄漏)`
    static let sceneUnsafe: String =
          "(unsafe|danger|\u{4E0D}\u{5B89}\u{5168}|\u{4E0D}\u{53EF}\u{4EE5}\u{9760}\u{8FD1}|"
        + "\u{4E0D}\u{80FD}\u{9760}\u{8FD1}|\u{522B}\u{9760}\u{8FD1}|\u{4E0D}\u{8981}\u{9760}"
        + "\u{8FD1}|\u{4E0D}\u{8981}\u{63A5}\u{8FD1}|(?:\u{73B0}\u{573A}|\u{5468}\u{56F4}|"
        + "\u{73AF}\u{5883}|\u{8FD9}\u{91CC}|\u{9644}\u{8FD1})(?:\u{6709}|\u{5B58}\u{5728}|"
        + "\u{5F88}|\u{6BD4}\u{8F83})?\u{5371}\u{9669}|(?:^|[\u{FF0C}\u{3002},.\u{FF01}!\\s])"
        + "\u{6709}\u{5371}\u{9669}(?:\u{7269}|\u{54C1})?|\u{5B58}\u{5728}\u{5371}\u{9669}|"
        + "\u{6709}\u{89E6}\u{7535}|\u{6709}\u{706B}|\u{6709}\u{8F66}\u{6D41}|\u{6709}\u{6CC4}"
        + "\u{6F0F})"

    /// JS/Kotlin source form: `(scene\s+safe|safe now|现场.*安全|周围.*安全|环境.*安全|已.*确认.*安全|已经.*确认.*安全|确认.*安全|安全了|可以.*(?:靠近|接近)|能够.*(?:靠近|接近)|能.*(?:靠近|接近)|(?:没有|无).*危险|靠近患者|接近患者|在患者(?:身边|身旁|旁边)|到患者(?:身边|身旁|旁边))`
    static let sceneSafe: String =
          "(scene\\s+safe|safe now|\u{73B0}\u{573A}.*\u{5B89}\u{5168}|\u{5468}\u{56F4}.*"
        + "\u{5B89}\u{5168}|\u{73AF}\u{5883}.*\u{5B89}\u{5168}|\u{5DF2}.*\u{786E}\u{8BA4}.*"
        + "\u{5B89}\u{5168}|\u{5DF2}\u{7ECF}.*\u{786E}\u{8BA4}.*\u{5B89}\u{5168}|\u{786E}"
        + "\u{8BA4}.*\u{5B89}\u{5168}|\u{5B89}\u{5168}\u{4E86}|\u{53EF}\u{4EE5}.*(?:\u{9760}"
        + "\u{8FD1}|\u{63A5}\u{8FD1})|\u{80FD}\u{591F}.*(?:\u{9760}\u{8FD1}|\u{63A5}\u{8FD1})|"
        + "\u{80FD}.*(?:\u{9760}\u{8FD1}|\u{63A5}\u{8FD1})|(?:\u{6CA1}\u{6709}|\u{65E0}).*"
        + "\u{5371}\u{9669}|\u{9760}\u{8FD1}\u{60A3}\u{8005}|\u{63A5}\u{8FD1}\u{60A3}\u{8005}|"
        + "\u{5728}\u{60A3}\u{8005}(?:\u{8EAB}\u{8FB9}|\u{8EAB}\u{65C1}|\u{65C1}\u{8FB9})|"
        + "\u{5230}\u{60A3}\u{8005}(?:\u{8EAB}\u{8FB9}|\u{8EAB}\u{65C1}|\u{65C1}\u{8FB9}))"

    /// JS/Kotlin source form: `(unresponsive|no response|not responding|没反应|没有反应|没有回应|没回应|叫不醒|喊不醒|拍不醒|无反应|不醒)`
    static let patientUnresponsive: String =
          "(unresponsive|no response|not responding|\u{6CA1}\u{53CD}\u{5E94}|\u{6CA1}\u{6709}"
        + "\u{53CD}\u{5E94}|\u{6CA1}\u{6709}\u{56DE}\u{5E94}|\u{6CA1}\u{56DE}\u{5E94}|\u{53EB}"
        + "\u{4E0D}\u{9192}|\u{558A}\u{4E0D}\u{9192}|\u{62CD}\u{4E0D}\u{9192}|\u{65E0}\u{53CD}"
        + "\u{5E94}|\u{4E0D}\u{9192})"

    /// JS/Kotlin source form: `(responsive|responding|有反应|醒了|会回应)`
    static let patientResponsive: String =
          "(responsive|responding|\u{6709}\u{53CD}\u{5E94}|\u{9192}\u{4E86}|\u{4F1A}\u{56DE}"
        + "\u{5E94})"

    /// JS/Kotlin source form: `(gasping|agonal|喘息|濒死呼吸|喘一下|偶尔喘|只是?喘|只有.*喘|一阵一阵喘|点头样呼吸|点头一样呼吸|偶尔点头)`
    static let agonalBreathing: String =
          "(gasping|agonal|\u{5598}\u{606F}|\u{6FD2}\u{6B7B}\u{547C}\u{5438}|\u{5598}\u{4E00}"
        + "\u{4E0B}|\u{5076}\u{5C14}\u{5598}|\u{53EA}\u{662F}?\u{5598}|\u{53EA}\u{6709}.*"
        + "\u{5598}|\u{4E00}\u{9635}\u{4E00}\u{9635}\u{5598}|\u{70B9}\u{5934}\u{6837}\u{547C}"
        + "\u{5438}|\u{70B9}\u{5934}\u{4E00}\u{6837}\u{547C}\u{5438}|\u{5076}\u{5C14}\u{70B9}"
        + "\u{5934})"

    /// JS/Kotlin source form: `(not breathing|no breathing|abnormal breathing|没有正常呼吸|没有呼吸|没呼吸|无呼吸|没气|没有气|没喘气|胸口(?:没|没有|不)(?:动|起伏)|看不到(?:胸口)?起伏|呼吸不正常|不正常呼吸)`
    static let noNormalBreathing: String =
          "(not breathing|no breathing|abnormal breathing|\u{6CA1}\u{6709}\u{6B63}\u{5E38}"
        + "\u{547C}\u{5438}|\u{6CA1}\u{6709}\u{547C}\u{5438}|\u{6CA1}\u{547C}\u{5438}|\u{65E0}"
        + "\u{547C}\u{5438}|\u{6CA1}\u{6C14}|\u{6CA1}\u{6709}\u{6C14}|\u{6CA1}\u{5598}\u{6C14}|"
        + "\u{80F8}\u{53E3}(?:\u{6CA1}|\u{6CA1}\u{6709}|\u{4E0D})(?:\u{52A8}|\u{8D77}\u{4F0F})|"
        + "\u{770B}\u{4E0D}\u{5230}(?:\u{80F8}\u{53E3})?\u{8D77}\u{4F0F}|\u{547C}\u{5438}"
        + "\u{4E0D}\u{6B63}\u{5E38}|\u{4E0D}\u{6B63}\u{5E38}\u{547C}\u{5438})"

    /// JS/Kotlin source form: `(normal breathing|breathing normally|正常呼吸|有正常呼吸)`
    static let normalBreathing: String =
          "(normal breathing|breathing normally|\u{6B63}\u{5E38}\u{547C}\u{5438}|\u{6709}"
        + "\u{6B63}\u{5E38}\u{547C}\u{5438})"

    /// JS/Kotlin source form: `(醒过来了?|苏醒了?|清醒了?|缓过来了?|缓过神|恢复了?(?:意识|知觉|过来)?|活过来了?|有意识了)`
    static let patientRecovered: String =
          "(\u{9192}\u{8FC7}\u{6765}\u{4E86}?|\u{82CF}\u{9192}\u{4E86}?|\u{6E05}\u{9192}"
        + "\u{4E86}?|\u{7F13}\u{8FC7}\u{6765}\u{4E86}?|\u{7F13}\u{8FC7}\u{795E}|\u{6062}"
        + "\u{590D}\u{4E86}?(?:\u{610F}\u{8BC6}|\u{77E5}\u{89C9}|\u{8FC7}\u{6765})?|\u{6D3B}"
        + "\u{8FC7}\u{6765}\u{4E86}?|\u{6709}\u{610F}\u{8BC6}\u{4E86})"

    /// JS/Kotlin source form: `(?:他|她)?(?:又|开始|现在)?(?:动了|动一下|动了一下|有动静|睁眼了?|睁开眼了?|有反应了|有脉搏|脉搏回来|心跳(?:回来|恢复)了?|又有呼吸|又能呼吸|有呼吸了|开始呼吸了?|在喘气|喘气了|会动了)`
    static let signsOfLife: String =
          "(?:\u{4ED6}|\u{5979})?(?:\u{53C8}|\u{5F00}\u{59CB}|\u{73B0}\u{5728})?(?:\u{52A8}"
        + "\u{4E86}|\u{52A8}\u{4E00}\u{4E0B}|\u{52A8}\u{4E86}\u{4E00}\u{4E0B}|\u{6709}\u{52A8}"
        + "\u{9759}|\u{7741}\u{773C}\u{4E86}?|\u{7741}\u{5F00}\u{773C}\u{4E86}?|\u{6709}"
        + "\u{53CD}\u{5E94}\u{4E86}|\u{6709}\u{8109}\u{640F}|\u{8109}\u{640F}\u{56DE}\u{6765}|"
        + "\u{5FC3}\u{8DF3}(?:\u{56DE}\u{6765}|\u{6062}\u{590D})\u{4E86}?|\u{53C8}\u{6709}"
        + "\u{547C}\u{5438}|\u{53C8}\u{80FD}\u{547C}\u{5438}|\u{6709}\u{547C}\u{5438}\u{4E86}|"
        + "\u{5F00}\u{59CB}\u{547C}\u{5438}\u{4E86}?|\u{5728}\u{5598}\u{6C14}|\u{5598}\u{6C14}"
        + "\u{4E86}|\u{4F1A}\u{52A8}\u{4E86})"

    /// JS/Kotlin source form: `(按得对|按的对|这样.*(可以|对吗|行吗)|我.*按.*(对吗|可以吗|行吗)|我爱的对吗|我爱你的对吗|位置.*对吗|节奏.*对吗|质量.*怎么样)`
    static let askCprQuality: String =
          "(\u{6309}\u{5F97}\u{5BF9}|\u{6309}\u{7684}\u{5BF9}|\u{8FD9}\u{6837}.*(\u{53EF}"
        + "\u{4EE5}|\u{5BF9}\u{5417}|\u{884C}\u{5417})|\u{6211}.*\u{6309}.*(\u{5BF9}\u{5417}|"
        + "\u{53EF}\u{4EE5}\u{5417}|\u{884C}\u{5417})|\u{6211}\u{7231}\u{7684}\u{5BF9}\u{5417}|"
        + "\u{6211}\u{7231}\u{4F60}\u{7684}\u{5BF9}\u{5417}|\u{4F4D}\u{7F6E}.*\u{5BF9}\u{5417}|"
        + "\u{8282}\u{594F}.*\u{5BF9}\u{5417}|\u{8D28}\u{91CF}.*\u{600E}\u{4E48}\u{6837})"

    /// JS/Kotlin source form: `(能不能停|能不能听|可不可以停|可以停|能停|要不要停|是不是.*停|还要(?:再|继续)?按(?:吗|多久)?|还要按多久|按到什么时候|一直(?:这样|这么)?按(?:吗|下去)?|要一直按|就这样一直按|一直按到什么时候|一直按多久)`
    static let askCanStop: String =
          "(\u{80FD}\u{4E0D}\u{80FD}\u{505C}|\u{80FD}\u{4E0D}\u{80FD}\u{542C}|\u{53EF}\u{4E0D}"
        + "\u{53EF}\u{4EE5}\u{505C}|\u{53EF}\u{4EE5}\u{505C}|\u{80FD}\u{505C}|\u{8981}\u{4E0D}"
        + "\u{8981}\u{505C}|\u{662F}\u{4E0D}\u{662F}.*\u{505C}|\u{8FD8}\u{8981}(?:\u{518D}|"
        + "\u{7EE7}\u{7EED})?\u{6309}(?:\u{5417}|\u{591A}\u{4E45})?|\u{8FD8}\u{8981}\u{6309}"
        + "\u{591A}\u{4E45}|\u{6309}\u{5230}\u{4EC0}\u{4E48}\u{65F6}\u{5019}|\u{4E00}\u{76F4}(?"
        + ":\u{8FD9}\u{6837}|\u{8FD9}\u{4E48})?\u{6309}(?:\u{5417}|\u{4E0B}\u{53BB})?|\u{8981}"
        + "\u{4E00}\u{76F4}\u{6309}|\u{5C31}\u{8FD9}\u{6837}\u{4E00}\u{76F4}\u{6309}|\u{4E00}"
        + "\u{76F4}\u{6309}\u{5230}\u{4EC0}\u{4E48}\u{65F6}\u{5019}|\u{4E00}\u{76F4}\u{6309}"
        + "\u{591A}\u{4E45})"

    /// JS/Kotlin source form: `(?:aed|a\s*e\s*d|除颤仪|除颤器|自动体外除颤(?:仪|器)?|电击器|[说需]?[除出]?颤[仪姨器]|出差[一姨仪疑]|说?差[一姨仪疑]).*?(来了|到了|到达|拿来|拿来了|取来|取来了|送来|送来了)|(?:来了|到了|到达|拿来了|取来了|送来了).*?(aed|a\s*e\s*d|除颤仪|除颤器|自动体外除颤(?:仪|器)?|电击器|[说需]?[除出]?颤[仪姨器]|出差[一姨仪疑]|说?差[一姨仪疑])`
    static let aedAvailable: String =
          "(?:aed|a\\s*e\\s*d|\u{9664}\u{98A4}\u{4EEA}|\u{9664}\u{98A4}\u{5668}|\u{81EA}"
        + "\u{52A8}\u{4F53}\u{5916}\u{9664}\u{98A4}(?:\u{4EEA}|\u{5668})?|\u{7535}\u{51FB}"
        + "\u{5668}|[\u{8BF4}\u{9700}]?[\u{9664}\u{51FA}]?\u{98A4}[\u{4EEA}\u{59E8}\u{5668}]|"
        + "\u{51FA}\u{5DEE}[\u{4E00}\u{59E8}\u{4EEA}\u{7591}]|\u{8BF4}?\u{5DEE}[\u{4E00}"
        + "\u{59E8}\u{4EEA}\u{7591}]).*?(\u{6765}\u{4E86}|\u{5230}\u{4E86}|\u{5230}\u{8FBE}|"
        + "\u{62FF}\u{6765}|\u{62FF}\u{6765}\u{4E86}|\u{53D6}\u{6765}|\u{53D6}\u{6765}\u{4E86}|"
        + "\u{9001}\u{6765}|\u{9001}\u{6765}\u{4E86})|(?:\u{6765}\u{4E86}|\u{5230}\u{4E86}|"
        + "\u{5230}\u{8FBE}|\u{62FF}\u{6765}\u{4E86}|\u{53D6}\u{6765}\u{4E86}|\u{9001}\u{6765}"
        + "\u{4E86}).*?(aed|a\\s*e\\s*d|\u{9664}\u{98A4}\u{4EEA}|\u{9664}\u{98A4}\u{5668}|"
        + "\u{81EA}\u{52A8}\u{4F53}\u{5916}\u{9664}\u{98A4}(?:\u{4EEA}|\u{5668})?|\u{7535}"
        + "\u{51FB}\u{5668}|[\u{8BF4}\u{9700}]?[\u{9664}\u{51FA}]?\u{98A4}[\u{4EEA}\u{59E8}"
        + "\u{5668}]|\u{51FA}\u{5DEE}[\u{4E00}\u{59E8}\u{4EEA}\u{7591}]|\u{8BF4}?\u{5DEE}["
        + "\u{4E00}\u{59E8}\u{4EEA}\u{7591}])"

    /// JS/Kotlin source form: `(?:(?:aed|a\s*e\s*d|除颤仪|除颤器|自动体外除颤(?:仪|器)?|电击器|[说需]?[除出]?颤[仪姨器]|出差[一姨仪疑]|说?差[一姨仪疑]).*?(?:按压|CPR|心肺复苏).*?(?:交替|轮换|配合|怎么交替|怎么配合)|(?:按压|CPR|心肺复苏).*?(?:aed|a\s*e\s*d|除颤仪|除颤器|自动体外除颤(?:仪|器)?|电击器|[说需]?[除出]?颤[仪姨器]|出差[一姨仪疑]|说?差[一姨仪疑]).*?(?:交替|轮换|配合|怎么交替|怎么配合))`
    static let askAedCprAlternation: String =
          "(?:(?:aed|a\\s*e\\s*d|\u{9664}\u{98A4}\u{4EEA}|\u{9664}\u{98A4}\u{5668}|\u{81EA}"
        + "\u{52A8}\u{4F53}\u{5916}\u{9664}\u{98A4}(?:\u{4EEA}|\u{5668})?|\u{7535}\u{51FB}"
        + "\u{5668}|[\u{8BF4}\u{9700}]?[\u{9664}\u{51FA}]?\u{98A4}[\u{4EEA}\u{59E8}\u{5668}]|"
        + "\u{51FA}\u{5DEE}[\u{4E00}\u{59E8}\u{4EEA}\u{7591}]|\u{8BF4}?\u{5DEE}[\u{4E00}"
        + "\u{59E8}\u{4EEA}\u{7591}]).*?(?:\u{6309}\u{538B}|CPR|\u{5FC3}\u{80BA}\u{590D}"
        + "\u{82CF}).*?(?:\u{4EA4}\u{66FF}|\u{8F6E}\u{6362}|\u{914D}\u{5408}|\u{600E}\u{4E48}"
        + "\u{4EA4}\u{66FF}|\u{600E}\u{4E48}\u{914D}\u{5408})|(?:\u{6309}\u{538B}|CPR|\u{5FC3}"
        + "\u{80BA}\u{590D}\u{82CF}).*?(?:aed|a\\s*e\\s*d|\u{9664}\u{98A4}\u{4EEA}|\u{9664}"
        + "\u{98A4}\u{5668}|\u{81EA}\u{52A8}\u{4F53}\u{5916}\u{9664}\u{98A4}(?:\u{4EEA}|"
        + "\u{5668})?|\u{7535}\u{51FB}\u{5668}|[\u{8BF4}\u{9700}]?[\u{9664}\u{51FA}]?\u{98A4}["
        + "\u{4EEA}\u{59E8}\u{5668}]|\u{51FA}\u{5DEE}[\u{4E00}\u{59E8}\u{4EEA}\u{7591}]|"
        + "\u{8BF4}?\u{5DEE}[\u{4E00}\u{59E8}\u{4EEA}\u{7591}]).*?(?:\u{4EA4}\u{66FF}|\u{8F6E}"
        + "\u{6362}|\u{914D}\u{5408}|\u{600E}\u{4E48}\u{4EA4}\u{66FF}|\u{600E}\u{4E48}\u{914D}"
        + "\u{5408}))"

    /// JS/Kotlin source form: `(?:aed|a\s*e\s*d|除颤仪|除颤器|自动体外除颤(?:仪|器)?|电击器|[说需]?[除出]?颤[仪姨器]|出差[一姨仪疑]|说?差[一姨仪疑]).*?(怎么办|怎么用|要怎么做|怎么做|在哪|在哪里|贴哪|怎么贴|怎么打开)`
    static let askAedHelp: String =
          "(?:aed|a\\s*e\\s*d|\u{9664}\u{98A4}\u{4EEA}|\u{9664}\u{98A4}\u{5668}|\u{81EA}"
        + "\u{52A8}\u{4F53}\u{5916}\u{9664}\u{98A4}(?:\u{4EEA}|\u{5668})?|\u{7535}\u{51FB}"
        + "\u{5668}|[\u{8BF4}\u{9700}]?[\u{9664}\u{51FA}]?\u{98A4}[\u{4EEA}\u{59E8}\u{5668}]|"
        + "\u{51FA}\u{5DEE}[\u{4E00}\u{59E8}\u{4EEA}\u{7591}]|\u{8BF4}?\u{5DEE}[\u{4E00}"
        + "\u{59E8}\u{4EEA}\u{7591}]).*?(\u{600E}\u{4E48}\u{529E}|\u{600E}\u{4E48}\u{7528}|"
        + "\u{8981}\u{600E}\u{4E48}\u{505A}|\u{600E}\u{4E48}\u{505A}|\u{5728}\u{54EA}|\u{5728}"
        + "\u{54EA}\u{91CC}|\u{8D34}\u{54EA}|\u{600E}\u{4E48}\u{8D34}|\u{600E}\u{4E48}\u{6253}"
        + "\u{5F00})"

    /// JS/Kotlin source form: `(下一步|接下来|现在怎么办|现在做什么|然后呢|下一步做什么|我该怎么办)`
    static let askNextStep: String =
          "(\u{4E0B}\u{4E00}\u{6B65}|\u{63A5}\u{4E0B}\u{6765}|\u{73B0}\u{5728}\u{600E}\u{4E48}"
        + "\u{529E}|\u{73B0}\u{5728}\u{505A}\u{4EC0}\u{4E48}|\u{7136}\u{540E}\u{5462}|\u{4E0B}"
        + "\u{4E00}\u{6B65}\u{505A}\u{4EC0}\u{4E48}|\u{6211}\u{8BE5}\u{600E}\u{4E48}\u{529E})"

    /// JS/Kotlin source form: `(要不要.*120|需不需要.*120|现在.*打120|120.*要不要|120.*需不需要|急救电话.*要不要|急救电话.*打吗)`
    static let askEmergencyCall: String =
          "(\u{8981}\u{4E0D}\u{8981}.*120|\u{9700}\u{4E0D}\u{9700}\u{8981}.*120|\u{73B0}"
        + "\u{5728}.*\u{6253}120|120.*\u{8981}\u{4E0D}\u{8981}|120.*\u{9700}\u{4E0D}\u{9700}"
        + "\u{8981}|\u{6025}\u{6551}\u{7535}\u{8BDD}.*\u{8981}\u{4E0D}\u{8981}|\u{6025}\u{6551}"
        + "\u{7535}\u{8BDD}.*\u{6253}\u{5417})"

    /// JS/Kotlin source form: `(called|call connected|(?:120|幺二零|一二零).*(已打|打了|拨打|已拨|接通|多打)|(?:已|已经)?(?:拨打|拨通|打了?|呼叫|多打)\s*(?:120|幺二零|一二零)|急救电话.*(通|打))`
    static let emergencyCalled: String =
          "(called|call connected|(?:120|\u{5E7A}\u{4E8C}\u{96F6}|\u{4E00}\u{4E8C}\u{96F6}).*("
        + "\u{5DF2}\u{6253}|\u{6253}\u{4E86}|\u{62E8}\u{6253}|\u{5DF2}\u{62E8}|\u{63A5}\u{901A}"
        + "|\u{591A}\u{6253})|(?:\u{5DF2}|\u{5DF2}\u{7ECF})?(?:\u{62E8}\u{6253}|\u{62E8}"
        + "\u{901A}|\u{6253}\u{4E86}?|\u{547C}\u{53EB}|\u{591A}\u{6253})\\s*(?:120|\u{5E7A}"
        + "\u{4E8C}\u{96F6}|\u{4E00}\u{4E8C}\u{96F6})|\u{6025}\u{6551}\u{7535}\u{8BDD}.*("
        + "\u{901A}|\u{6253}))"

    /// JS/Kotlin source form: `(continue cpr|start cpr|start pressing|keep pressing|准备好了?|准备就绪|准备好了.*开始|我好了|我们好了|可以开始|可以按|来吧|开始吧|开始压|开始按|现在开始|马上开始|这就开始|开始胸外按压|开始 CPR|开始心肺复苏|继续按|继续胸外按压|继续 CPR|继续心肺复苏|怎么按压|如何按压|按压怎么做|怎么开始按压|我来按压|我来压|我现在按压|现在按压)`
    static let continueCpr: String =
          "(continue cpr|start cpr|start pressing|keep pressing|\u{51C6}\u{5907}\u{597D}"
        + "\u{4E86}?|\u{51C6}\u{5907}\u{5C31}\u{7EEA}|\u{51C6}\u{5907}\u{597D}\u{4E86}.*"
        + "\u{5F00}\u{59CB}|\u{6211}\u{597D}\u{4E86}|\u{6211}\u{4EEC}\u{597D}\u{4E86}|\u{53EF}"
        + "\u{4EE5}\u{5F00}\u{59CB}|\u{53EF}\u{4EE5}\u{6309}|\u{6765}\u{5427}|\u{5F00}\u{59CB}"
        + "\u{5427}|\u{5F00}\u{59CB}\u{538B}|\u{5F00}\u{59CB}\u{6309}|\u{73B0}\u{5728}\u{5F00}"
        + "\u{59CB}|\u{9A6C}\u{4E0A}\u{5F00}\u{59CB}|\u{8FD9}\u{5C31}\u{5F00}\u{59CB}|\u{5F00}"
        + "\u{59CB}\u{80F8}\u{5916}\u{6309}\u{538B}|\u{5F00}\u{59CB} CPR|\u{5F00}\u{59CB}"
        + "\u{5FC3}\u{80BA}\u{590D}\u{82CF}|\u{7EE7}\u{7EED}\u{6309}|\u{7EE7}\u{7EED}\u{80F8}"
        + "\u{5916}\u{6309}\u{538B}|\u{7EE7}\u{7EED} CPR|\u{7EE7}\u{7EED}\u{5FC3}\u{80BA}"
        + "\u{590D}\u{82CF}|\u{600E}\u{4E48}\u{6309}\u{538B}|\u{5982}\u{4F55}\u{6309}\u{538B}|"
        + "\u{6309}\u{538B}\u{600E}\u{4E48}\u{505A}|\u{600E}\u{4E48}\u{5F00}\u{59CB}\u{6309}"
        + "\u{538B}|\u{6211}\u{6765}\u{6309}\u{538B}|\u{6211}\u{6765}\u{538B}|\u{6211}\u{73B0}"
        + "\u{5728}\u{6309}\u{538B}|\u{73B0}\u{5728}\u{6309}\u{538B})"

    /// JS/Kotlin source form: `(paramedics|ems arrived|ambulance arrived|(?:120|幺二零|一二零).*(到|来|到了|来了|到达)|急救员.*(到|来)|急救人员.*(到|来|大佬)|救[护货]车.*(到|来)|医生.*(到|来)|医护.*(到|来|赶到)|救援.*(到|来))`
    static let paramedicsArrived: String =
          "(paramedics|ems arrived|ambulance arrived|(?:120|\u{5E7A}\u{4E8C}\u{96F6}|\u{4E00}"
        + "\u{4E8C}\u{96F6}).*(\u{5230}|\u{6765}|\u{5230}\u{4E86}|\u{6765}\u{4E86}|\u{5230}"
        + "\u{8FBE})|\u{6025}\u{6551}\u{5458}.*(\u{5230}|\u{6765})|\u{6025}\u{6551}\u{4EBA}"
        + "\u{5458}.*(\u{5230}|\u{6765}|\u{5927}\u{4F6C})|\u{6551}[\u{62A4}\u{8D27}]\u{8F66}.*("
        + "\u{5230}|\u{6765})|\u{533B}\u{751F}.*(\u{5230}|\u{6765})|\u{533B}\u{62A4}.*(\u{5230}"
        + "|\u{6765}|\u{8D76}\u{5230})|\u{6551}\u{63F4}.*(\u{5230}|\u{6765}))"

    /// JS/Kotlin source form: `(按了\s*\d+\s*[次下]?|压了\s*\d+\s*[次下]?|按了三十|压了三十|已经按了|已经在按|在按了|按完了|压完了|按了|压了)`
    static let compressionsReported: String =
          "(\u{6309}\u{4E86}\\s*\\d+\\s*[\u{6B21}\u{4E0B}]?|\u{538B}\u{4E86}\\s*\\d+\\s*["
        + "\u{6B21}\u{4E0B}]?|\u{6309}\u{4E86}\u{4E09}\u{5341}|\u{538B}\u{4E86}\u{4E09}\u{5341}"
        + "|\u{5DF2}\u{7ECF}\u{6309}\u{4E86}|\u{5DF2}\u{7ECF}\u{5728}\u{6309}|\u{5728}\u{6309}"
        + "\u{4E86}|\u{6309}\u{5B8C}\u{4E86}|\u{538B}\u{5B8C}\u{4E86}|\u{6309}\u{4E86}|\u{538B}"
        + "\u{4E86})"

    /// JS/Kotlin source form: `(放好了|摆好了|做好了|弄好了|放好啦|明白了?|懂了|知道了|可以了|完成了|搞定了?|好啦|(?<!准备)好了)`
    static let stepDone: String =
          "(\u{653E}\u{597D}\u{4E86}|\u{6446}\u{597D}\u{4E86}|\u{505A}\u{597D}\u{4E86}|\u{5F04}"
        + "\u{597D}\u{4E86}|\u{653E}\u{597D}\u{5566}|\u{660E}\u{767D}\u{4E86}?|\u{61C2}\u{4E86}"
        + "|\u{77E5}\u{9053}\u{4E86}|\u{53EF}\u{4EE5}\u{4E86}|\u{5B8C}\u{6210}\u{4E86}|\u{641E}"
        + "\u{5B9A}\u{4E86}?|\u{597D}\u{5566}|(?<!\u{51C6}\u{5907})\u{597D}\u{4E86})"

    // MARK: - Standalone guards

    /// JS/Kotlin source form: `(有没有反应|是否有反应|有反应吗|有反应么|有反应嘛|有反应没有|还有没有反应|没(?:有)?反应[吗么嘛]|无反应[吗么嘛])`
    static let responseCheckQuestion: String =
          "(\u{6709}\u{6CA1}\u{6709}\u{53CD}\u{5E94}|\u{662F}\u{5426}\u{6709}\u{53CD}\u{5E94}|"
        + "\u{6709}\u{53CD}\u{5E94}\u{5417}|\u{6709}\u{53CD}\u{5E94}\u{4E48}|\u{6709}\u{53CD}"
        + "\u{5E94}\u{561B}|\u{6709}\u{53CD}\u{5E94}\u{6CA1}\u{6709}|\u{8FD8}\u{6709}\u{6CA1}"
        + "\u{6709}\u{53CD}\u{5E94}|\u{6CA1}(?:\u{6709})?\u{53CD}\u{5E94}[\u{5417}\u{4E48}"
        + "\u{561B}]|\u{65E0}\u{53CD}\u{5E94}[\u{5417}\u{4E48}\u{561B}])"

    /// JS/Kotlin source form: `(?:120|\u5e7a\u4e8c\u96f6|\u4e00\u4e8c\u96f6|\u6551[\u62a4\u8d27]\u8f66|\u6025\u6551(?:\u5458|\u4eba\u5458)?|\u533b\u62a4|\u6551\u63f4|ems|ambulance|paramedics)`
    static let paramedicsSubject: String =
          "(?:120|\\u5e7a\\u4e8c\\u96f6|\\u4e00\\u4e8c\\u96f6|\\u6551[\\u62a4\\u8d27]\\u8f66|\\"
        + "u6025\\u6551(?:\\u5458|\\u4eba\\u5458)?|\\u533b\\u62a4|\\u6551\\u63f4|ems|ambulance|"
        + "paramedics)"

    /// JS/Kotlin source form: `(?:\u8fd8\u6ca1|\u8fd8\u672a|\u6ca1\u6709|\u6ca1|\u672a|\u5c1a\u672a).{0,8}(?:\u5230|\u6765|\u5230\u8fbe)|(?:\u5230|\u6765|\u5230\u8fbe).{0,4}(?:\u524d|\u4e4b\u524d|\u4ee5\u524d)|(?:\u6765\u7684?\u8def\u4e0a|\u5728\u8def\u4e0a)|before|notyet|notarrived|hasn'?tarrived`
    static let paramedicsNegatedOrHypothetical: String =
          "(?:\\u8fd8\\u6ca1|\\u8fd8\\u672a|\\u6ca1\\u6709|\\u6ca1|\\u672a|\\u5c1a\\u672a).{0,8"
        + "}(?:\\u5230|\\u6765|\\u5230\\u8fbe)|(?:\\u5230|\\u6765|\\u5230\\u8fbe).{0,4}(?:\\u52"
        + "4d|\\u4e4b\\u524d|\\u4ee5\\u524d)|(?:\\u6765\\u7684?\\u8def\\u4e0a|\\u5728\\u8def\\u"
        + "4e0a)|before|notyet|notarrived|hasn'?tarrived"

    /// JS/Kotlin source form: `(好像|可能|似乎|大概|也许|不确定|不太确定|不太清楚|不清楚|看不清|看不太清|没看清|看不出|听不清|说不准|说不清|不好说|拿不准|不知道|maybe|not sure|seems|unclear|hard to tell)`
    static let uncertainty: String =
          "(\u{597D}\u{50CF}|\u{53EF}\u{80FD}|\u{4F3C}\u{4E4E}|\u{5927}\u{6982}|\u{4E5F}"
        + "\u{8BB8}|\u{4E0D}\u{786E}\u{5B9A}|\u{4E0D}\u{592A}\u{786E}\u{5B9A}|\u{4E0D}\u{592A}"
        + "\u{6E05}\u{695A}|\u{4E0D}\u{6E05}\u{695A}|\u{770B}\u{4E0D}\u{6E05}|\u{770B}\u{4E0D}"
        + "\u{592A}\u{6E05}|\u{6CA1}\u{770B}\u{6E05}|\u{770B}\u{4E0D}\u{51FA}|\u{542C}\u{4E0D}"
        + "\u{6E05}|\u{8BF4}\u{4E0D}\u{51C6}|\u{8BF4}\u{4E0D}\u{6E05}|\u{4E0D}\u{597D}\u{8BF4}|"
        + "\u{62FF}\u{4E0D}\u{51C6}|\u{4E0D}\u{77E5}\u{9053}|maybe|not sure|seems|unclear|hard "
        + "to tell)"

    /// JS/Kotlin source form: `(没有\s*(但是|但|不过|可是)|不是\s*(但是|但|不过|可是)|no\s+but|not\s+but)`
    static let contrastiveNegation: String =
          "(\u{6CA1}\u{6709}\\s*(\u{4F46}\u{662F}|\u{4F46}|\u{4E0D}\u{8FC7}|\u{53EF}\u{662F})|"
        + "\u{4E0D}\u{662F}\\s*(\u{4F46}\u{662F}|\u{4F46}|\u{4E0D}\u{8FC7}|\u{53EF}\u{662F})|no"
        + "\\s+but|not\\s+but)"

    /// JS/Kotlin source form: `(有没有|有无|是不是|是否|有没|还有没有|有还是没有)`
    static let polarQuestion: String =
          "(\u{6709}\u{6CA1}\u{6709}|\u{6709}\u{65E0}|\u{662F}\u{4E0D}\u{662F}|\u{662F}\u{5426}"
        + "|\u{6709}\u{6CA1}|\u{8FD8}\u{6709}\u{6CA1}\u{6709}|\u{6709}\u{8FD8}\u{662F}\u{6CA1}"
        + "\u{6709})"

    /// JS/Kotlin source form: `((?:^|[\s，。,.])(?:开始|继续)(?:吧|啊|了)?(?:$|[\s，。,.])|准备\s*(好|就绪|ok|完毕)|准备好(了|啦)?|我?(已经)?准备好|我(?:们)?好了|可以开始|可以按|开始吧|继续吧|来吧|这就开始|马上开始|现在开始|开始压|开按|开始按|开始胸外按压|继续按|继续胸外按压|开始\s*cpr|继续\s*cpr|开始心肺复苏|继续心肺复苏|怎么按压|如何按压|按压怎么做|怎么开始按压|ready|let'?s\s*start|start\s*cpr|continue\s*cpr)`
    static let s6ReadyStart: String =
          "((?:^|[\\s\u{FF0C}\u{3002},.])(?:\u{5F00}\u{59CB}|\u{7EE7}\u{7EED})(?:\u{5427}|"
        + "\u{554A}|\u{4E86})?(?:$|[\\s\u{FF0C}\u{3002},.])|\u{51C6}\u{5907}\\s*(\u{597D}|"
        + "\u{5C31}\u{7EEA}|ok|\u{5B8C}\u{6BD5})|\u{51C6}\u{5907}\u{597D}(\u{4E86}|\u{5566})?|"
        + "\u{6211}?(\u{5DF2}\u{7ECF})?\u{51C6}\u{5907}\u{597D}|\u{6211}(?:\u{4EEC})?\u{597D}"
        + "\u{4E86}|\u{53EF}\u{4EE5}\u{5F00}\u{59CB}|\u{53EF}\u{4EE5}\u{6309}|\u{5F00}\u{59CB}"
        + "\u{5427}|\u{7EE7}\u{7EED}\u{5427}|\u{6765}\u{5427}|\u{8FD9}\u{5C31}\u{5F00}\u{59CB}|"
        + "\u{9A6C}\u{4E0A}\u{5F00}\u{59CB}|\u{73B0}\u{5728}\u{5F00}\u{59CB}|\u{5F00}\u{59CB}"
        + "\u{538B}|\u{5F00}\u{6309}|\u{5F00}\u{59CB}\u{6309}|\u{5F00}\u{59CB}\u{80F8}\u{5916}"
        + "\u{6309}\u{538B}|\u{7EE7}\u{7EED}\u{6309}|\u{7EE7}\u{7EED}\u{80F8}\u{5916}\u{6309}"
        + "\u{538B}|\u{5F00}\u{59CB}\\s*cpr|\u{7EE7}\u{7EED}\\s*cpr|\u{5F00}\u{59CB}\u{5FC3}"
        + "\u{80BA}\u{590D}\u{82CF}|\u{7EE7}\u{7EED}\u{5FC3}\u{80BA}\u{590D}\u{82CF}|\u{600E}"
        + "\u{4E48}\u{6309}\u{538B}|\u{5982}\u{4F55}\u{6309}\u{538B}|\u{6309}\u{538B}\u{600E}"
        + "\u{4E48}\u{505A}|\u{600E}\u{4E48}\u{5F00}\u{59CB}\u{6309}\u{538B}|ready|let'?s\\s*st"
        + "art|start\\s*cpr|continue\\s*cpr)"

    /// JS/Kotlin source form: `^(好|好的|好啊|好了|行|行了|可以)$`
    static let s5s6ShortAck: String =
          "^(\u{597D}|\u{597D}\u{7684}|\u{597D}\u{554A}|\u{597D}\u{4E86}|\u{884C}|\u{884C}"
        + "\u{4E86}|\u{53EF}\u{4EE5})$"

    /// JS/Kotlin source form: `^(?:我|我们)?(?:已|已经)?(?:好|好了|准备好了|准备就绪)(?:可以)?(?:开始|按压|开按)?(?:吧|了)?$`
    static let readinessReady: String =
          "^(?:\u{6211}|\u{6211}\u{4EEC})?(?:\u{5DF2}|\u{5DF2}\u{7ECF})?(?:\u{597D}|\u{597D}"
        + "\u{4E86}|\u{51C6}\u{5907}\u{597D}\u{4E86}|\u{51C6}\u{5907}\u{5C31}\u{7EEA})(?:"
        + "\u{53EF}\u{4EE5})?(?:\u{5F00}\u{59CB}|\u{6309}\u{538B}|\u{5F00}\u{6309})?(?:\u{5427}"
        + "|\u{4E86})?$"

    /// JS/Kotlin source form: `^(?:我|我们)?(?:可以|能)(?:开始|按|按压|压)(?:了|吧)?$`
    static let readinessCanStart: String =
          "^(?:\u{6211}|\u{6211}\u{4EEC})?(?:\u{53EF}\u{4EE5}|\u{80FD})(?:\u{5F00}\u{59CB}|"
        + "\u{6309}|\u{6309}\u{538B}|\u{538B})(?:\u{4E86}|\u{5427})?$"

    /// JS/Kotlin source form: `^(?:来吧|开始压吧|开始压|开按吧|现在压|马上压|这就压)$`
    static let readinessImperative: String =
          "^(?:\u{6765}\u{5427}|\u{5F00}\u{59CB}\u{538B}\u{5427}|\u{5F00}\u{59CB}\u{538B}|"
        + "\u{5F00}\u{6309}\u{5427}|\u{73B0}\u{5728}\u{538B}|\u{9A6C}\u{4E0A}\u{538B}|\u{8FD9}"
        + "\u{5C31}\u{538B})$"

    /// JS/Kotlin source form: `(没有反应|没反应|无反应|叫不醒|no response|not responding|unresponsive)`
    static let clearUnresponsive: String =
          "(\u{6CA1}\u{6709}\u{53CD}\u{5E94}|\u{6CA1}\u{53CD}\u{5E94}|\u{65E0}\u{53CD}\u{5E94}|"
        + "\u{53EB}\u{4E0D}\u{9192}|no response|not responding|unresponsive)"

    /// JS/Kotlin source form: `(没有正常呼吸|没有呼吸|没呼吸|无呼吸|not breathing|no breathing)`
    static let clearNoBreathing: String =
          "(\u{6CA1}\u{6709}\u{6B63}\u{5E38}\u{547C}\u{5438}|\u{6CA1}\u{6709}\u{547C}\u{5438}|"
        + "\u{6CA1}\u{547C}\u{5438}|\u{65E0}\u{547C}\u{5438}|not breathing|no breathing)"

    // MARK: - RuleBasedBreathingNluClassifier (EdgeTinyNluResolver.kt)

    /// JS/Kotlin source form: `(有没有|是否|是不是|算不算|还算|有无).{0,8}(呼吸|喘气|起伏)|(呼吸|喘气|起伏).{0,6}(吗|么|嘛|呢)`
    static let breathingQuestionPattern: String =
          "(\u{6709}\u{6CA1}\u{6709}|\u{662F}\u{5426}|\u{662F}\u{4E0D}\u{662F}|\u{7B97}\u{4E0D}"
        + "\u{7B97}|\u{8FD8}\u{7B97}|\u{6709}\u{65E0}).{0,8}(\u{547C}\u{5438}|\u{5598}\u{6C14}|"
        + "\u{8D77}\u{4F0F})|(\u{547C}\u{5438}|\u{5598}\u{6C14}|\u{8D77}\u{4F0F}).{0,6}("
        + "\u{5417}|\u{4E48}|\u{561B}|\u{5462})"

    /// JS/Kotlin source form: `(agonal|gasping|濒死呼吸|喘息|偶尔喘|只是?喘|点头样呼吸|点头一样呼吸|偶尔点头)`
    static let agonalPattern: String =
          "(agonal|gasping|\u{6FD2}\u{6B7B}\u{547C}\u{5438}|\u{5598}\u{606F}|\u{5076}\u{5C14}"
        + "\u{5598}|\u{53EA}\u{662F}?\u{5598}|\u{70B9}\u{5934}\u{6837}\u{547C}\u{5438}|\u{70B9}"
        + "\u{5934}\u{4E00}\u{6837}\u{547C}\u{5438}|\u{5076}\u{5C14}\u{70B9}\u{5934})"

    /// JS/Kotlin source form: `(没\s*有?\s*正常呼吸|无\s*正常呼吸|呼吸不正常|不正常呼吸|没有呼吸|没呼吸|无呼吸|没气|没有气|没喘气|停止呼吸|不喘气|not breathing|no breathing|abnormal breathing)`
    static let absentNormalPattern: String =
          "(\u{6CA1}\\s*\u{6709}?\\s*\u{6B63}\u{5E38}\u{547C}\u{5438}|\u{65E0}\\s*\u{6B63}"
        + "\u{5E38}\u{547C}\u{5438}|\u{547C}\u{5438}\u{4E0D}\u{6B63}\u{5E38}|\u{4E0D}\u{6B63}"
        + "\u{5E38}\u{547C}\u{5438}|\u{6CA1}\u{6709}\u{547C}\u{5438}|\u{6CA1}\u{547C}\u{5438}|"
        + "\u{65E0}\u{547C}\u{5438}|\u{6CA1}\u{6C14}|\u{6CA1}\u{6709}\u{6C14}|\u{6CA1}\u{5598}"
        + "\u{6C14}|\u{505C}\u{6B62}\u{547C}\u{5438}|\u{4E0D}\u{5598}\u{6C14}|not breathing|no "
        + "breathing|abnormal breathing)"

    /// JS/Kotlin source form: `(胸口|胸部|胸廓|肚子|腹部).{0,6}(没|没有|不|看不到).{0,6}(动|起伏)|(看不到|没有).{0,6}(胸口|胸部|胸廓|肚子|腹部).{0,6}(动|起伏)`
    static let absentMovementPattern: String =
          "(\u{80F8}\u{53E3}|\u{80F8}\u{90E8}|\u{80F8}\u{5ED3}|\u{809A}\u{5B50}|\u{8179}"
        + "\u{90E8}).{0,6}(\u{6CA1}|\u{6CA1}\u{6709}|\u{4E0D}|\u{770B}\u{4E0D}\u{5230}).{0,6}("
        + "\u{52A8}|\u{8D77}\u{4F0F})|(\u{770B}\u{4E0D}\u{5230}|\u{6CA1}\u{6709}).{0,6}("
        + "\u{80F8}\u{53E3}|\u{80F8}\u{90E8}|\u{80F8}\u{5ED3}|\u{809A}\u{5B50}|\u{8179}\u{90E8}"
        + ").{0,6}(\u{52A8}|\u{8D77}\u{4F0F})"

    /// JS/Kotlin source form: `(有正常呼吸|正常呼吸|呼吸正常|呼吸平稳|breathing normally|normal breathing)`
    static let presentNormalPattern: String =
          "(\u{6709}\u{6B63}\u{5E38}\u{547C}\u{5438}|\u{6B63}\u{5E38}\u{547C}\u{5438}|\u{547C}"
        + "\u{5438}\u{6B63}\u{5E38}|\u{547C}\u{5438}\u{5E73}\u{7A33}|breathing normally|normal "
        + "breathing)"

    /// JS/Kotlin source form: `(胸口|胸部|胸廓|肚子|腹部).{0,6}(有|看到|能看到).{0,6}(动|起伏)|(有|看到|能看到).{0,6}(胸口|胸部|胸廓|肚子|腹部).{0,6}(动|起伏)`
    static let presentMovementPattern: String =
          "(\u{80F8}\u{53E3}|\u{80F8}\u{90E8}|\u{80F8}\u{5ED3}|\u{809A}\u{5B50}|\u{8179}"
        + "\u{90E8}).{0,6}(\u{6709}|\u{770B}\u{5230}|\u{80FD}\u{770B}\u{5230}).{0,6}(\u{52A8}|"
        + "\u{8D77}\u{4F0F})|(\u{6709}|\u{770B}\u{5230}|\u{80FD}\u{770B}\u{5230}).{0,6}("
        + "\u{80F8}\u{53E3}|\u{80F8}\u{90E8}|\u{80F8}\u{5ED3}|\u{809A}\u{5B50}|\u{8179}\u{90E8}"
        + ").{0,6}(\u{52A8}|\u{8D77}\u{4F0F})"

    /// JS/Kotlin source form: `(不确定|不知道|看不清|听不清|说不准|分不清|好像|可能).{0,10}(呼吸|喘气|起伏)|呼吸.{0,6}(不确定|不清楚|说不准)`
    static let uncertainPattern: String =
          "(\u{4E0D}\u{786E}\u{5B9A}|\u{4E0D}\u{77E5}\u{9053}|\u{770B}\u{4E0D}\u{6E05}|\u{542C}"
        + "\u{4E0D}\u{6E05}|\u{8BF4}\u{4E0D}\u{51C6}|\u{5206}\u{4E0D}\u{6E05}|\u{597D}\u{50CF}|"
        + "\u{53EF}\u{80FD}).{0,10}(\u{547C}\u{5438}|\u{5598}\u{6C14}|\u{8D77}\u{4F0F})|"
        + "\u{547C}\u{5438}.{0,6}(\u{4E0D}\u{786E}\u{5B9A}|\u{4E0D}\u{6E05}\u{695A}|\u{8BF4}"
        + "\u{4E0D}\u{51C6})"

}
