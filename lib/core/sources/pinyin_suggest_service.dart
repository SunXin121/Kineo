import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import '../utils/http_client.dart';
import '../utils/title_cleaner.dart';

/// Lightweight Pinyin-initial & fuzzy title suggestion engine tailored for
/// TV remote D-pad and fast keyboard search.
///
/// Combines:
/// 1. Local zero-latency initial matching over loaded catalogs (Douban hot
///    items, active site home, watch history, favorites, search history) plus
///    a curated hot-title fallback dictionary.
/// 2. Direct domestic online suggest endpoints (iQiyi primary + Bilibili
///    secondary) with 2.5s timeout and graceful fallback on network/JSON error.
class PinyinSuggestService {
  PinyinSuggestService({HttpClient? httpClient})
      : _http = httpClient ?? HttpClient();

  final HttpClient _http;
  final LinkedHashMap<String, List<String>> _onlineCache = LinkedHashMap();
  final Map<String, Future<List<String>>> _onlineInFlight = {};

  static const int _maxOnlineCache = 256;
  static const int _maxInitialsCache = 4096;
  static const Duration _onlineTimeout = Duration(milliseconds: 2500);
  static final RegExp _initialQueryPattern = RegExp(r'^[a-zA-Z0-9]{2,24}$');
  static final RegExp _cjkPattern = RegExp(r'[\u4e00-\u9fff]');
  static final RegExp _multiSpaceRe = RegExp(r'\s+');

  static final LinkedHashMap<String, ({String primary, String alt})>
      _initialsLru = LinkedHashMap();

  static const List<String> _noiseKeywords = [
    '免费全集',
    '全集免费',
    '在线观看',
    '免费观看',
    '高清完整版',
    '完整版免费',
    '演员表',
    '大结局',
    '剧情介绍',
    '分集剧情',
    '百度百科',
    '网盘资源',
    '百度云',
    '迅雷下载',
  ];

  static const List<String> defaultHotTitles = [
    '庆余年',
    '庆余年第二季',
    '生化危机',
    '流浪地球',
    '流浪地球2',
    '狂飙',
    '繁花',
    '唐朝诡事录',
    '大奉打更人',
    '莲花楼',
    '甄嬛传',
    '三体',
    '漫长的季节',
    '长相思',
    '陈情令',
    '琅琊榜',
    '潜伏',
    '西游记',
    '肖申克的救赎',
    '星际穿越',
    '盗梦空间',
    '哪吒之魔童闹海',
    '封神第一部',
    '热辣滚烫',
    '飞驰人生2',
    '第二十条',
    '周处除三害',
    '九龙城寨之围城',
    '墨雨云间',
    '玫瑰的故事',
    '与凤行',
    '追风者',
    '我的阿勒泰',
    '边水往事',
    '雪迷宫',
    '小巷人家',
    '永夜星河',
    '九重紫',
    '猎罪图鉴',
    '国色芳华',
    '异人之下',
    '沙丘2',
    '奥本海默',
    '死侍与金刚狼',
    '功夫熊猫4',
    '哈利波特',
    '指环王',
    '复仇者联盟',
    '阿凡达',
  ];

  /// 3,755 GB2312 Level-1 characters grouped strictly by Pinyin initial.
  static const Map<String, String> _gb2312Buckets = {
    'a': '啊阿埃挨哎唉哀皑癌蔼矮艾碍爱隘鞍氨安俺按暗岸胺案肮昂盎凹敖熬翱袄傲奥懊澳',
    'b': '芭捌扒叭吧笆八疤巴拔跋靶把耙坝霸罢爸白柏百摆佰败拜稗斑班搬扳般颁板版扮拌伴瓣半办绊邦帮梆榜膀绑棒磅蚌镑傍谤苞胞包褒剥薄雹保堡饱宝抱报暴豹鲍爆杯碑悲卑北辈背贝钡倍狈备惫焙被奔苯本笨崩绷甭泵蹦迸逼鼻比鄙笔彼碧蓖蔽毕毙毖币庇痹闭敝弊必辟壁臂避陛鞭边编贬扁便变卞辨辩辫遍标彪膘表鳖憋别瘪彬斌濒滨宾摈兵冰柄丙秉饼炳病并玻菠播拨钵波博勃搏铂箔伯帛舶脖膊渤泊驳捕卜哺补埠不布步簿部怖',
    'c': '擦猜裁材才财睬踩采彩菜蔡餐参蚕残惭惨灿苍舱仓沧藏操糙槽曹草厕策侧册测层蹭插叉茬茶查碴搽察岔差诧拆柴豺搀掺蝉馋谗缠铲产阐颤昌猖场尝常长偿肠厂敞畅唱倡超抄钞朝嘲潮巢吵炒车扯撤掣彻澈郴臣辰尘晨忱沉陈趁衬撑称城橙成呈乘程惩澄诚承逞骋秤吃痴持匙池迟弛驰耻齿侈尺赤翅斥炽充冲虫崇宠抽酬畴踌稠愁筹仇绸瞅丑臭初出橱厨躇锄雏滁除楚础储矗搐触处揣川穿椽传船喘串疮窗幢床闯创吹炊捶锤垂春椿醇唇淳纯蠢戳绰疵茨磁雌辞慈瓷词此刺赐次聪葱囱匆从丛凑粗醋簇促蹿篡窜摧崔催脆瘁粹淬翠村存寸磋撮搓措挫错',
    'd': '搭达答瘩打大呆歹傣戴带殆代贷袋待逮怠耽担丹单郸掸胆旦氮但惮淡诞弹蛋当挡党荡档刀捣蹈倒岛祷导到稻悼道盗德得的蹬灯登等瞪凳邓堤低滴迪敌笛狄涤翟嫡抵底地蒂第帝弟递缔颠掂滇碘点典靛垫电佃甸店惦奠淀殿碉叼雕凋刁掉吊钓调跌爹碟蝶迭谍叠丁盯叮钉顶鼎锭定订丢东冬董懂动栋侗恫冻洞兜抖斗陡豆逗痘都督毒犊独读堵睹赌杜镀肚度渡妒端短锻段断缎堆兑队对墩吨蹲敦顿囤钝盾遁掇哆多夺垛躲朵跺舵剁惰堕',
    'e': '蛾峨鹅俄额讹娥恶厄扼遏鄂饿恩而儿耳尔饵洱二贰',
    'f': '发罚筏伐乏阀法珐藩帆番翻樊矾钒繁凡烦反返范贩犯饭泛坊芳方肪房防妨仿访纺放菲非啡飞肥匪诽吠肺废沸费芬酚吩氛分纷坟焚汾粉奋份忿愤粪丰封枫蜂峰锋风疯烽逢冯缝讽奉凤佛否夫敷肤孵扶拂辐幅氟符伏俘服浮涪福袱弗甫抚辅俯釜斧脯腑府腐赴副覆赋复傅付阜父腹负富讣附妇缚咐',
    'g': '噶嘎该改概钙盖溉干甘杆柑竿肝赶感秆敢赣冈刚钢缸肛纲岗港杠篙皋高膏羔糕搞镐稿告哥歌搁戈鸽胳疙割革葛格蛤阁隔铬个各给根跟耕更庚羹埂耿梗工攻功恭龚供躬公宫弓巩汞拱贡共钩勾沟苟狗垢构购够辜菇咕箍估沽孤姑鼓古蛊骨谷股故顾固雇刮瓜剐寡挂褂乖拐怪棺关官冠观管馆罐惯灌贯光广逛瑰规圭硅归龟闺轨鬼诡癸桂柜跪贵刽辊滚棍锅郭国果裹过',
    'h': '哈骸孩海氦亥害骇酣憨邯韩含涵寒函喊罕翰撼捍旱憾悍焊汗汉夯杭航壕嚎豪毫郝好耗号浩呵喝荷菏核禾和何合盒貉阂河涸赫褐鹤贺嘿黑痕很狠恨哼亨横衡恒轰哄烘虹鸿洪宏弘红喉侯猴吼厚候后呼乎忽瑚壶葫胡蝴狐糊湖弧虎唬护互沪户花哗华猾滑画划化话槐徊怀淮坏欢环桓还缓换患患唤痪豢焕涣宦幻荒慌黄磺蝗簧皇凰惶煌晃幌恍谎灰挥辉徽恢蛔回毁悔慧卉惠晦贿秽会烩汇讳诲绘荤昏婚魂浑混豁活伙火获或惑霍货祸',
    'j': '击圾基机畸稽积箕肌饥迹激讥鸡姬绩缉吉极棘辑籍集及急疾汲即嫉级挤几脊己蓟技冀季伎祭剂悸济寄寂计记既忌际妓继纪嘉枷夹佳家加荚颊贾甲钾假稼价架驾嫁歼监坚尖笺间煎兼肩艰奸缄茧检柬碱硷拣捡简俭剪减荐槛鉴践贱见键箭件健舰剑饯渐溅涧建僵姜将浆江疆蒋桨奖讲匠酱降蕉椒礁焦胶交郊浇骄娇嚼搅铰矫侥脚狡角饺缴绞剿教酵轿较叫窖揭接皆秸街阶截劫节桔杰捷睫竭洁结解姐戒藉芥界借介疥诫届巾筋斤金今津襟紧锦仅谨进靳晋禁近烬浸尽劲荆兢茎睛晶鲸京惊精粳经井警景颈静境敬镜径痉靖竟竞净炯窘揪究纠玖韭久灸九酒厩救旧臼舅咎就疚鞠拘狙疽居驹菊局咀矩举沮聚拒据巨具距踞锯俱句惧炬剧捐鹃娟倦眷卷绢撅攫抉掘倔爵觉决诀绝均菌钧军君峻俊竣浚郡骏',
    'k': '喀咖卡咯开揩楷凯慨刊堪勘坎砍看康慷糠扛抗亢炕考拷烤靠坷苛柯棵磕颗科壳咳可渴克刻客课肯啃垦恳坑吭空恐孔控抠口扣寇枯哭窟苦酷库裤夸垮挎跨胯块筷侩快宽款匡筐狂框矿眶旷况亏盔岿窥葵奎魁傀馈愧溃坤昆捆困括扩廓阔',
    'l': '垃拉喇蜡腊辣啦莱来赖蓝婪栏拦篮阑兰澜谰揽览懒缆烂滥琅榔狼廊郎朗浪捞劳牢老佬姥酪烙涝勒乐雷镭蕾磊累儡垒擂肋类泪棱楞冷厘梨犁黎篱狸离漓理李里鲤礼莉荔吏栗丽厉励砾历利傈例俐痢立粒沥隶力璃哩俩联莲连镰廉怜涟帘敛脸链恋炼练粮凉梁粱良两辆量晾亮谅撩聊僚疗燎寥辽潦了撂镣廖料列裂烈劣猎琳林磷霖临邻鳞淋凛赁吝拎玲菱零龄铃伶羚凌灵陵岭领另令溜琉榴硫馏留刘瘤流柳六龙聋咙笼窿隆垄拢陇楼娄搂篓漏陋芦卢颅庐炉掳卤虏鲁麓碌露路赂鹿潞禄录陆戮驴吕铝侣旅履屡缕虑氯律率滤绿峦挛孪滦卵乱掠略抡轮伦仑沦纶论萝螺罗逻锣箩骡裸落洛骆络',
    'm': '妈麻玛码蚂马骂嘛吗埋买麦卖迈脉瞒馒蛮满蔓曼慢漫谩芒茫盲氓忙莽猫茅锚毛矛铆卯茂冒帽貌贸么玫枚梅酶霉煤没眉媒镁每美昧寐妹媚门闷们萌蒙檬盟锰猛梦孟眯醚靡糜迷谜弥米秘觅泌蜜密幂棉眠绵冕免勉娩缅面苗描瞄藐秒渺庙妙蔑灭民抿皿敏悯闽明螟鸣铭名命谬摸摹蘑模膜磨摩魔抹末莫墨默沫漠寞陌谋牟某拇牡亩姆母墓暮幕募慕木目睦牧穆',
    'n': '拿哪呐钠那娜纳氖乃奶耐奈南男难囊挠脑恼闹淖呢馁内嫩能妮霓倪泥尼拟你匿腻逆溺蔫拈年碾撵捻念娘酿鸟尿捏聂孽啮镊镍涅您柠狞凝宁拧泞牛扭钮纽脓浓农弄奴努怒女暖虐疟挪懦糯诺',
    'o': '哦欧鸥殴藕呕偶沤',
    'p': '啪趴爬帕怕琶拍排牌徘湃派攀潘盘磐盼畔判叛乓庞旁耪胖抛咆刨炮袍跑泡呸胚培裴赔陪配佩沛喷盆砰抨烹澎彭蓬棚硼篷膨朋鹏捧碰坯砒霹批披劈琵毗啤脾疲皮匹痞僻屁譬篇偏片骗飘漂瓢票撇瞥拼频贫品聘乒坪苹萍平凭瓶评屏坡泼颇婆破魄迫粕剖扑铺仆莆葡菩蒲埔朴圃普浦谱曝瀑',
    'q': '期欺栖戚妻七凄漆柒沏其棋奇歧畦崎脐齐旗祈祁骑起岂乞企启契砌器气迄弃汽泣讫掐恰洽牵扦钎铅千迁签仟谦乾黔钱钳前潜遣浅谴堑嵌欠歉枪呛腔羌墙蔷强抢橇锹敲悄桥瞧乔侨巧鞘撬翘峭俏窍切茄且怯窃钦侵亲秦琴勤芹擒禽寝沁青轻氢倾卿清擎晴氰情顷请庆琼穷秋丘邱球求囚酋泅趋区蛆曲躯屈驱渠取娶龋趣去圈颧权醛泉全痊拳犬券劝缺炔瘸却鹊榷确雀裙群',
    'r': '然燃冉染瓤壤攘嚷让饶扰绕惹热壬仁人忍韧任认刃妊纫扔仍日戎茸蓉荣融熔溶容绒冗揉柔肉茹蠕儒孺如辱乳汝入褥软阮蕊瑞锐闰润若弱',
    's': '撒洒萨腮鳃塞赛三叁伞散桑嗓丧搔骚扫嫂瑟色涩森僧莎砂杀刹沙纱傻啥煞筛晒珊苫杉山删煽衫闪陕擅赡膳善汕扇缮墒伤商赏晌上尚裳梢捎稍烧芍勺韶少哨邵绍奢赊蛇舌舍赦摄射慑涉社设砷申呻伸身深娠绅神沈审婶甚肾慎渗声生甥牲升绳省盛剩胜圣师失狮施湿诗尸虱十石拾时什食蚀实识史矢使屎驶始式示士世柿事拭誓逝势是嗜噬适仕侍释饰氏市恃室视试收手首守寿授售受瘦兽蔬枢梳殊抒输叔舒淑疏书赎孰熟薯暑曙署蜀黍鼠属术述树束戍竖墅庶数漱恕刷耍摔衰甩帅栓拴霜双爽谁水睡税吮瞬顺舜说硕朔烁斯撕嘶思私司丝死肆寺嗣四伺似饲巳松耸怂颂送宋讼诵搜艘擞嗽苏酥俗素速粟僳塑溯宿诉肃酸蒜算虽隋随绥髓碎岁穗遂隧祟孙损笋蓑梭唆缩琐索锁所',
    't': '塌他它她塔獭挞蹋踏胎苔抬台泰酞太态汰坍摊贪瘫滩坛檀痰潭谭谈坦毯袒碳探叹炭汤塘搪堂棠膛唐糖倘躺淌趟烫掏涛滔绦萄桃逃淘陶讨套特藤腾疼誊梯剔踢锑提题蹄啼体替嚏惕涕剃屉天添填田甜恬舔腆挑条迢眺跳贴铁帖厅听烃汀廷停亭庭挺艇通桐酮瞳同铜彤童桶捅筒统痛偷投头透凸秃突图徒途涂屠土吐兔湍团推颓腿蜕褪退吞屯臀拖托脱鸵陀驮驼椭妥拓唾',
    'w': '挖哇蛙洼娃瓦袜歪外豌弯湾玩顽丸烷完碗挽晚皖惋宛婉万腕汪王亡枉网往旺望忘妄威巍微危韦违桅围唯惟为潍维苇萎委伟伪尾纬未蔚味畏胃喂魏位渭谓尉慰卫瘟温蚊文闻纹吻稳紊问嗡翁瓮挝蜗涡窝我斡卧握沃巫呜钨乌污诬屋无芜梧吾吴毋武五捂午舞伍侮坞戊雾晤物勿务悟误',
    'x': '昔熙析西硒矽晰嘻吸锡牺稀息希悉膝夕惜熄烯溪汐犀檄袭席习媳喜铣洗系隙戏细瞎虾匣霞辖暇峡侠狭下厦夏吓掀锨先仙鲜纤咸贤衔舷闲涎弦嫌显险现献县腺馅羡宪陷限线相厢镶香箱襄湘乡翔祥详想响享项巷橡像向象萧硝霄削哮嚣销消宵淆晓小孝校肖啸笑效楔些歇蝎鞋协挟携邪斜胁谐写械卸蟹懈泄泻谢谢屑薪芯锌欣辛新忻心信衅星腥猩惺兴刑型形邢行醒幸杏性姓兄凶胸匈汹雄熊休修羞朽嗅锈秀袖绣墟戌需虚嘘须徐许蓄酗叙旭序畜恤絮婿绪续轩喧宣悬旋玄选癣眩绚靴薛学穴雪血勋熏循旬询寻驯巡殉汛训讯逊迅',
    'y': '压押鸦鸭呀丫芽牙蚜崖衙涯雅哑亚讶焉咽阉烟淹盐严研蜒岩延言颜阎炎沿奄掩眼衍演艳堰燕厌砚雁唁彦焰宴谚验殃央鸯秧杨扬佯疡羊洋阳氧仰痒养样漾邀腰妖瑶摇尧遥窑谣姚咬舀药要耀椰噎耶爷野冶也页掖业叶曳腋夜液一壹医揖铱依伊衣颐夷遗移仪胰疑沂宜姨彝椅蚁倚已乙矣以艺抑易邑屹亿役臆逸肄疫亦裔意毅忆义益溢诣议谊译异翼翌绎茵荫因殷音阴姻吟银淫寅饮尹引隐印英樱婴鹰应缨莹萤营荧蝇迎赢盈影颖硬映哟拥佣臃痈庸雍踊蛹咏泳涌永恿勇用幽优悠忧尤由邮铀犹油游酉有友右佑釉诱又幼迂淤于盂榆虞愚舆余俞逾鱼愉渝渔隅予娱雨与屿禹宇语羽玉域芋郁吁遇喻峪御愈欲狱育誉浴寓裕预豫驭鸳渊冤元垣袁原援辕园员圆猿源缘远苑愿怨院曰约越跃钥岳粤月悦阅耘云郧匀陨允运蕴酝晕韵孕',
    'z': '匝砸杂栽哉灾宰载再在咱攒暂赞赃脏葬遭糟凿藻枣早澡蚤躁噪造皂灶燥责择则泽贼怎增憎曾赠扎喳渣札轧铡闸眨栅榨咋乍炸诈摘斋宅窄债寨瞻毡詹粘沾盏斩辗崭展蘸栈占战站湛绽樟章彰漳张掌涨杖丈帐账仗胀瘴障招昭找沼赵照罩兆肇召遮折哲蛰辙者锗蔗这浙珍斟真甄砧臻贞针侦枕疹诊震振镇阵蒸挣睁征狰争怔整拯正政帧症郑证芝枝支吱蜘知肢脂汁之织职直植殖执值侄址指止趾只旨纸志挚掷至致置帜峙制智秩稚质炙痔滞治窒中盅忠钟衷终种肿重仲众舟周州洲诌粥轴肘帚咒皱宙昼骤珠株蛛朱猪诸诛逐竹烛煮拄瞩嘱主著柱助蛀贮铸筑住注祝驻抓爪拽专砖转撰赚篆桩庄装妆撞壮状椎锥追赘坠缀谆准捉拙卓桌琢茁酌啄着灼浊兹咨资姿滋淄孜紫仔籽滓子自渍字鬃棕踪宗综总纵邹走奏揍租足卒族祖诅阻组钻纂嘴醉最罪尊遵昨左佐柞做作坐座',
  };

  /// Common GB2312 Level-2 characters frequently seen in movie/drama titles.
  static const Map<String, String> _extraInitials = {
    '飙': 'b',
    '嬛': 'h',
    '琊': 'y',
    '吒': 'z',
    '芈': 'm',
    '囧': 'j',
    '曦': 'x',
    '曜': 'y',
    '昊': 'h',
    '睿': 'r',
    '饕': 't',
    '餮': 't',
    '魅': 'm',
    '雳': 'l',
    '凰': 'h',
    '麒': 'q',
    '麟': 'l',
    '翡': 'f',
    '瑾': 'j',
    '瑜': 'y',
    '岚': 'l',
    '琛': 'c',
    '琰': 'y',
    '奕': 'y',
    '宸': 'c',
    '晟': 's',
    '煜': 'y',
    '烨': 'y',
    '铠': 'k',
    '蛟': 'j',
    '鲲': 'k',
    '鹭': 'l',
    '鸢': 'y',
    '骁': 'x',
    '骐': 'q',
    '骥': 'j',
    '魑': 'c',
    '魍': 'w',
    '魉': 'l',
    '弑': 's',
    '烬': 'j',
    '黯': 'a',
    '澜': 'l',
    '汐': 'x',
    '漩': 'x',
    '凛': 'l',
    '冽': 'l',
    '霆': 't',
    '穹': 'q',
    '娅': 'y',
    '婷': 't',
    '嫣': 'y',
    '倩': 'q',
    '怡': 'y',
    '啰': 'l',
    '枭': 'x',
    '谍': 'd',
    '诡': 'g',
    '喆': 'z',
    '珺': 'j',
    '淼': 'm',
    '鑫': 'x',
    '焱': 'y',
    '森': 's',
    '轩': 'x',
    '祺': 'q',
    '祯': 'z',
    '禧': 'x',
    '昱': 'y',
    '昇': 's',
    '晏': 'y',
    '晗': 'h',
    '暄': 'x',
    '暧': 'a',
    '朦': 'm',
    '胧': 'l',
  };

  /// Common polyphone readings used in movie titles so both readings match.
  static const Map<String, String> _polyphones = {
    '重': 'zc',
    '长': 'cz',
    '藏': 'cz',
    '传': 'cz',
    '调': 'dt',
    '单': 'ds',
    '乐': 'ly',
    '行': 'xh',
    '朝': 'cz',
    '都': 'dc',
    '宿': 'sx',
    '降': 'jx',
    '角': 'jj',
    '奇': 'qj',
    '秘': 'mb',
    '泊': 'bp',
    '盛': 'sc',
  };

  static Map<int, int>? _charCodeUnitIndex;
  static Map<int, int>? _polyphoneAltCodeUnits;

  static Map<int, int> _ensureCodeUnitIndex() {
    final existing = _charCodeUnitIndex;
    if (existing != null) return existing;
    final map = <int, int>{};
    _gb2312Buckets.forEach((initial, chars) {
      final cu = initial.codeUnitAt(0);
      for (final rune in chars.runes) {
        map[rune] = cu;
      }
    });
    _extraInitials.forEach((char, initial) {
      final cu = initial.codeUnitAt(0);
      for (final rune in char.runes) {
        map[rune] = cu;
      }
    });
    _charCodeUnitIndex = map;
    return map;
  }

  static Map<int, int> _ensurePolyphoneIndex() {
    final existing = _polyphoneAltCodeUnits;
    if (existing != null) return existing;
    final map = <int, int>{};
    _polyphones.forEach((ch, poly) {
      if (poly.length > 1) {
        map[ch.runes.first] = poly.codeUnitAt(1);
      }
    });
    _polyphoneAltCodeUnits = map;
    return map;
  }

  static ({String primary, String alt}) _computeBothInitialsCached(String text) {
    final cached = _initialsLru.remove(text);
    if (cached != null) {
      _initialsLru[text] = cached;
      return cached;
    }

    final index = _ensureCodeUnitIndex();
    final polyMap = _ensurePolyphoneIndex();
    final len = text.length;
    final pOut = Uint8List(len);
    final aOut = Uint8List(len);
    var outLen = 0;
    var hasDiff = false;

    for (final rune in text.runes) {
      if (rune >= 0x41 && rune <= 0x5A) {
        final low = rune + 0x20;
        pOut[outLen] = low;
        aOut[outLen] = low;
        outLen++;
      } else if ((rune >= 0x61 && rune <= 0x7A) ||
          (rune >= 0x30 && rune <= 0x39)) {
        pOut[outLen] = rune;
        aOut[outLen] = rune;
        outLen++;
      } else {
        final primaryCu = index[rune];
        final altCu = polyMap[rune] ?? primaryCu;
        if (primaryCu != null) {
          pOut[outLen] = primaryCu;
          aOut[outLen] = altCu!;
          if (altCu != primaryCu) hasDiff = true;
          outLen++;
        } else if (altCu != null) {
          pOut[outLen] = altCu;
          aOut[outLen] = altCu;
          outLen++;
        }
      }
    }

    final primaryStr =
        String.fromCharCodes(Uint8List.sublistView(pOut, 0, outLen));
    final altStr = hasDiff
        ? String.fromCharCodes(Uint8List.sublistView(aOut, 0, outLen))
        : primaryStr;
    final pair = (primary: primaryStr, alt: altStr);
    _initialsLru[text] = pair;
    if (_initialsLru.length > _maxInitialsCache) {
      _initialsLru.remove(_initialsLru.keys.first);
    }
    return pair;
  }

  /// Returns true when [input] looks like 2+ pure ASCII letters/digits
  /// (e.g. `QYN`, `SHWJ`, `LLDQ2`), eligible for Pinyin-initial suggestions.
  static bool isPinyinInitialQuery(String input) {
    final trimmed = input.trim();
    return _initialQueryPattern.hasMatch(trimmed);
  }

  /// Converts a mixed Chinese / alphanumeric title into lowercase Pinyin
  /// initials (e.g. `'庆余年第二季'` -> `'qyndej'`, `'流浪地球2'` -> `'lldq2'`).
  static String toInitials(String text) {
    if (text.isEmpty) return '';
    return _computeBothInitialsCached(text).primary;
  }

  /// Returns true if [title] matches [query] either by primary Pinyin initials,
  /// polyphone initial variants, or case-insensitive substring.
  static bool matchesInitials(String title, String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return false;
    final clean = TitleCleaner.cleanTitle(title);
    final target = clean.isNotEmpty ? clean : title.trim();
    if (target.toLowerCase().contains(q)) return true;

    final pair = _computeBothInitialsCached(target);
    if (pair.primary.startsWith(q)) return true;
    if (pair.primary.contains(q) && q.length >= 3) return true;

    if (!identical(pair.alt, pair.primary) && pair.alt.startsWith(q)) {
      return true;
    }
    return false;
  }

  static String _toAlternateInitials(String text) {
    if (text.isEmpty) return '';
    return _computeBothInitialsCached(text).alt;
  }

  /// Matches local candidate titles against [query], ranking prefix initial
  /// matches ahead of substring matches.
  static List<String> matchLocalTitles(
    String query,
    Iterable<String> candidates, {
    int limit = 8,
  }) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return const [];

    final prefixMatches = <String>[];
    final containMatches = <String>[];
    final seen = <String>{};

    for (final raw in candidates) {
      final title = _normalizeSuggestionTitle(raw);
      if (title.isEmpty) continue;
      final dedupeKey = title.toLowerCase();
      if (seen.contains(dedupeKey)) continue;

      final initials = toInitials(title);
      final altInitials = _toAlternateInitials(title);
      if (initials.startsWith(q) || altInitials.startsWith(q)) {
        seen.add(dedupeKey);
        prefixMatches.add(title);
      } else if ((q.length >= 3 && initials.contains(q)) ||
          title.toLowerCase().contains(q)) {
        seen.add(dedupeKey);
        containMatches.add(title);
      }
    }

    return [...prefixMatches, ...containMatches].take(limit).toList();
  }

  /// Fetches and merges Pinyin-initial suggestions from local catalog titles
  /// and domestic public suggest APIs (iQiyi primary + Bilibili secondary).
  /// Never throws; returns local/built-in matches on any network failure.
  Future<List<String>> suggest(
    String query, {
    Iterable<String> localTitles = const [],
    int limit = 8,
  }) async {
    final trimmed = query.trim();
    if (!isPinyinInitialQuery(trimmed)) {
      return const [];
    }
    final key = trimmed.toLowerCase();

    final localMatches = matchLocalTitles(
      trimmed,
      [...localTitles, ...defaultHotTitles],
      limit: limit,
    );

    List<String>? onlineMatches = _onlineCache.remove(key);
    if (onlineMatches != null) {
      _onlineCache[key] = onlineMatches;
    } else {
      final inflight = _onlineInFlight[key];
      if (inflight != null) {
        onlineMatches = await inflight;
      } else {
        final future = () async {
          final results = await Future.wait<List<String>>([
            _fetchIqiyi(trimmed),
            _fetchBilibili(trimmed),
          ]);
          final mergedOnline = _mergeUnique(
            [...results[0], ...results[1]],
            query: key,
            limit: limit * 2,
          );
          if (mergedOnline.isNotEmpty) {
            _onlineCache.remove(key);
            _onlineCache[key] = mergedOnline;
            while (_onlineCache.length > _maxOnlineCache) {
              _onlineCache.remove(_onlineCache.keys.first);
            }
          }
          return mergedOnline;
        }();
        _onlineInFlight[key] = future;
        try {
          onlineMatches = await future;
        } finally {
          if (identical(_onlineInFlight[key], future)) {
            _onlineInFlight.remove(key);
          }
        }
      }
    }

    // Prioritize local catalog hits that match exact initials first, then
    // live online suggestions, then remaining local/hot fallbacks.
    final userLocalPrefix = matchLocalTitles(
      trimmed,
      localTitles,
      limit: 3,
    );
    return _mergeUnique(
      [...userLocalPrefix, ...onlineMatches, ...localMatches],
      query: key,
      limit: limit,
    );
  }

  Future<List<String>> _fetchIqiyi(String query) async {
    try {
      final decoded = await _http.getJson(
        'https://suggest.video.iqiyi.com/',
        queryParameters: {'if': 'mobile', 'key': query},
        mobileUa: true,
        receiveTimeout: _onlineTimeout,
      );
      return parseIqiyiSuggest(decoded, query: query);
    } catch (_) {
      return const [];
    }
  }

  Future<List<String>> _fetchBilibili(String query) async {
    try {
      final decoded = await _http.getJson(
        'https://s.search.bilibili.com/main/suggest',
        queryParameters: {'term': query},
        receiveTimeout: _onlineTimeout,
      );
      return parseBilibiliSuggest(decoded, query: query);
    } catch (_) {
      return const [];
    }
  }

  /// Pure parser for iQiyi suggest JSON (`{"code":"A00000","data":[...]}`).
  static List<String> parseIqiyiSuggest(
    dynamic decoded, {
    String query = '',
  }) {
    if (decoded is! Map) return const [];
    final data = decoded['data'];
    if (data is! List || data.isEmpty) return const [];

    final known = <String>[];
    final others = <String>[];
    final qLower = query.trim().toLowerCase();

    for (final raw in data) {
      if (raw is! Map) continue;
      final name = _normalizeSuggestionTitle((raw['name'] ?? '').toString());
      if (name.isEmpty) continue;
      if (qLower.isNotEmpty && name.toLowerCase() == qLower) continue;
      if (_isNoisySuggestion(name)) continue;

      final isKnown = raw['is_known_query'] == true;
      if (isKnown) {
        known.add(name);
      } else {
        others.add(name);
      }
    }

    return _mergeUnique([...known, ...others], query: qLower, limit: 10);
  }

  /// Pure parser for Bilibili suggest JSON (`{"code":0,"result":{"tag":[...]}}`).
  static List<String> parseBilibiliSuggest(
    dynamic decoded, {
    String query = '',
  }) {
    if (decoded is! Map) return const [];
    final result = decoded['result'];
    if (result is! Map) return const [];
    final tags = result['tag'];
    if (tags is! List || tags.isEmpty) return const [];

    final matchedInitials = <String>[];
    final others = <String>[];
    final qLower = query.trim().toLowerCase();

    for (final raw in tags) {
      if (raw is! Map) continue;
      final rawName =
          (raw['value'] ?? raw['name'] ?? raw['term'] ?? '').toString();
      final name = _normalizeSuggestionTitle(rawName);
      if (name.isEmpty) continue;
      if (qLower.isNotEmpty && name.toLowerCase() == qLower) continue;
      if (_isNoisySuggestion(name)) continue;

      if (qLower.isNotEmpty && matchesInitials(name, qLower)) {
        matchedInitials.add(name);
      } else if (_cjkPattern.hasMatch(name)) {
        others.add(name);
      }
    }

    return _mergeUnique(
      [...matchedInitials, ...others],
      query: qLower,
      limit: 10,
    );
  }

  static String _normalizeSuggestionTitle(String raw) {
    var s = raw.replaceAll(_multiSpaceRe, ' ').trim();
    if (s.isEmpty) return '';
    // Strip trailing promotional punctuation / brackets while keeping season info.
    s = TitleCleaner.cleanTitle(s);
    if (s.isEmpty) return raw.trim();
    if (s.length > 32) return '';
    return s;
  }

  static bool _isNoisySuggestion(String title) {
    if (!_cjkPattern.hasMatch(title) && title.length < 2) return true;
    for (final noise in _noiseKeywords) {
      if (title.contains(noise)) return true;
    }
    return false;
  }

  static List<String> _mergeUnique(
    Iterable<String> items, {
    required String query,
    required int limit,
  }) {
    final out = <String>[];
    final seen = <String>{};
    for (final raw in items) {
      final s = raw.trim();
      if (s.isEmpty) continue;
      final norm = s.toLowerCase().replaceAll(' ', '');
      if (query.isNotEmpty && norm == query) continue;
      if (!seen.add(norm)) continue;
      out.add(s);
      if (out.length >= limit) break;
    }
    return out;
  }
}
