# OpenFtp 隐私政策 / Privacy Policy

生效日期：2026-12-18

## 中文

### 一句话

OpenFtp 不收集、不上传、不共享任何个人信息。相机素材只留在你自己的 iPhone 上。

### 具体说明

1. **不收集数据**：App 内没有账号系统、没有统计 SDK、没有广告 SDK、没有崩溃上报，也不申请 IDFA。
2. **FTP 服务只在局域网**：App 在你的 iPhone 上启动一个 FTP 服务，供同一 Wi-Fi 下的相机或电脑上传原片。连接凭据（端口、用户名、密码）由你自行设置，只保存在本机 `NSUserDefaults` 中，不会发往任何服务器。
3. **素材落本地**：通过 FTP 收到的视频、照片写入 App 沙盒的 `Documents/FTP`（按日期建子目录），你可以用「文件」App 或电脑直接取走。App 不上传、不转存到云端、不做人脸识别等内容分析。
4. **处理在本机完成**：视频防抖、转码全部在设备本地进行，处理结果同样写在沙盒内。
5. **权限**：仅「本地网络」一项，用于让同一 Wi-Fi 的设备找到本机 FTP 服务。拒绝后 FTP 无法工作，其余功能不受影响。
6. **删除数据**：设置页「清理缓存」会删除沙盒内已收到的素材与中间文件；卸载 App 会一并清除全部本地数据。
7. **儿童**：本 App 不面向 13 岁以下儿童，也不收集任何年龄信息。
8. **变更**：若未来版本新增需要联网或收集数据的功能，会先更新本页并在 App 内提示。

### 联系方式

- 邮箱：alonefeizai@qq.com
- 作者：Yingwu Song（个人开发者）

## English

OpenFtp collects nothing. There is no account, no analytics, no ads, no crash reporting, and no IDFA. The built-in FTP server runs on your local Wi-Fi only; credentials stay in the app's local preferences. Files received over FTP are stored in the app sandbox (`Documents/FTP`, one sub-folder per date), processed on-device, and never uploaded anywhere. The only permission requested is Local Network, required for the FTP server to be reachable on the same Wi-Fi. Deleting the app removes all local data.

Contact: alonefeizai@qq.com