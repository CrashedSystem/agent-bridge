# Shizuku UserService reflection & manual Binder interface preservation
-keep class io.github.crashedsystem.agent_bridge.phone.background.PrivilegedDisplayService { *; }
-keep class io.github.crashedsystem.agent_bridge.phone.background.IPrivilegedDisplay** { *; }
-keep class **.phone.background.PrivilegedDisplayService { *; }
-keep class **.phone.background.IPrivilegedDisplay** { *; }
-keep class rikka.shizuku.** { *; }
