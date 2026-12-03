package com.ninebotfighterhud.app.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun UserGuideScreen(onBack: () -> Unit) {
    Scaffold(
        topBar = {
            TopAppBar(
                title = { Text("使用指南与常见问题", fontWeight = FontWeight.Bold) },
                navigationIcon = {
                    IconButton(onClick = onBack) {
                        Icon(Icons.AutoMirrored.Rounded.ArrowBack, contentDescription = "返回")
                    }
                }
            )
        }
    ) { innerPadding ->
        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding),
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            item("g1") {
                SectionCard("1. 车辆蓝牙联动与自动开屏") {
                    GuideItem(
                        "本地离线蓝牙凭证说明",
                        "本功能仅面向已合法持有本人车辆 BLE 凭证的个人自用测试。凭证仅加密保存在本机 Android Keystore 中，日常连接严格采用只读遥测与白名单开屏指令（0x23:0x71），绝不修改车辆参数。"
                    )
                    GuideItem(
                        "如果 0x01 模式未切屏",
                        "不同固件对开屏模式略有差异，可在车辆蓝牙设置页将开屏指令模式切换为「兼容导航容器 (0x02)」后重试，或点击「立即唤醒开屏」实车测试。"
                    )
                    GuideItem(
                        "霍尔车速倍率校准与加速超前补偿",
                        "当车辆稳态巡航（原始霍尔 ≥15 km/h、GPS 精度 ≤10m 持续 6 秒以上）时，App 会自动检测原始霍尔与实测 GPS 车速的比值（GPS / 原始霍尔），偏差 ≥2% 时弹窗推荐 3 位小数倍率；开启「加速超前补偿」可利用 50Hz 惯导抵消蓝牙+投屏编码往返耗时，对齐原车表显。"
                    )
                }
            }
            item("g2") {
                SectionCard("2. 投屏端口冲突与锁屏保活") {
                    GuideItem(
                        "报 5012/5013 端口被占用怎么办",
                        "请先关闭后台挂着的其他九号投屏应用，再重新点击「开始九号无线投屏」。"
                    )
                    GuideItem(
                        "熄屏放兜里不断流",
                        "开启「锁屏前台保活」，并在系统设置中将本 App 的电池优化设为「无限制」、定位权限设为「始终允许」，即可在 Android 锁屏放口袋时持续推流与更新导航。"
                    )
                }
            }
            item("g3") {
                SectionCard("3. 高德骑行导航 Key 与无网热点共存") {
                    GuideItem(
                        "务必选择「Web服务」类型 Key",
                        "前往高德开放平台创建 Key 时，服务平台必须勾选「Web服务」（非 Android SDK），IP 白名单留空即可。Key 仅加密存储于本机。"
                    )
                    GuideItem(
                        "连仪表无网热点如何保持移动网络导航",
                        "本 App 会自动将投屏 UDP 5012/5013 绑定至 Wi-Fi 网卡发送；连接九号仪表无网热点时若系统弹出「此 WLAN 无法访问互联网」，请选择「保持连接」，同时保持手机移动数据开启即可并行导航。"
                    )
                }
            }
            item("g4") {
                SectionCard("4. 彦阳保护板与原厂胎压") {
                    GuideItem(
                        "动能回收不是负功率？",
                        "因不同批次保护板排线或分流器方向差异，若加速与动能回收正负号反了，可在「电池」页将「彦阳电流方向极性」切换为「反向取反」，即刻生效无需重连。"
                    )
                    GuideItem(
                        "原厂胎压与 19 套主题安全区",
                        "若车上装有原厂胎压传感器，仪表顶部安全区下方会自动浮现前后胎压与胎温（无传感器自动隐藏）；全部 19 套皮肤在九号避让模式下均严格保持顶部与右上原生卡片区域纯黑零遮挡。"
                    )
                }
            }
        }
    }
}

@Composable
private fun GuideItem(title: String, detail: String) {
    Column(verticalArrangement = Arrangement.spacedBy(3.dp)) {
        Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
        Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}
