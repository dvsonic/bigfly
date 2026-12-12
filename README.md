# bigfly

大型飞虫的测试体验。按 Rojo 部分托管：Git 管代码，Roblox 上的 place 管场景和资源。

Universe `10780656063`，Place `104082099231566`。

## 分工

Git 里是 `src/` 的脚本，以及 `FlyRemotes`、`FetchClip`。

留在测试体验里、不进 Git：

- Workspace、Lighting、Terrain
- `ServerStorage.TaibaiAnimationLibrary`
- `ReplicatedStorage.TaibaiAnimations.CoreClips`
- `StarterPack.TaibaiJian`

`default.project.json` 里标了 `$ignoreUnknownInstances` 的服务，Connect 时不会删掉 Studio 里多出来的实例。

## 开发

1. `aftman install`
2. `pwsh scripts/serve.ps1`
3. 在 Studio 打开这个测试体验，用 Rojo 插件 Connect
4. 代码只改 `src/`。被 Rojo 管理的脚本不要在 Studio 里改，下次同步会盖掉
5. 场景、光照、动画库、剑在 Studio 里改，然后保存到 Roblox

提交前运行 `pwsh scripts/check.ps1`。需要格式化时运行 `pwsh scripts/fmt.ps1`。

## 脚本

- `scripts/serve.ps1`：启动 `rojo serve`，把 `src/` 同步进已打开的测试体验
- `scripts/check.ps1`：`stylua --check`、`selene`、`rojo build`
- `scripts/fmt.ps1`：按 `stylua.toml` 格式化 `src/`
- `scripts/build.ps1`：生成 `build/place.rbxl`，只用来确认项目文件能构建

`build/place.rbxl` 没有场景、地形、动画库和剑。不要把它发布到测试体验，否则会覆盖这些内容。代码进入体验的方式是 `serve.ps1` 然后 Connect。

`.env` 不提交。当前开发不发布 place，用不到里面的密钥。

## 目录

- `src/client` → `StarterPlayer.StarterPlayerScripts`
- `src/server` → `ServerScriptService`
- `src/serverstorage/TaibaiSwordFactory.luau` → `ServerStorage.TaibaiSwordFactory`
- `src/replicated/BigFly` → `ReplicatedStorage.BigFly`
- `src/replicated/TaibaiAnimations` → `ReplicatedStorage.TaibaiAnimations`（不含 `CoreClips`）
