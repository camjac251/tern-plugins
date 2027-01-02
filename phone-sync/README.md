# Phone Sync

Tern on iPhone, iPad and Android has no way to install plugins. You can only copy their folders into the app by hand, again after every update. With Phone Sync you do that once: from then on it copies the other plugins of your computer to your phone, whenever you say so.

## Setting it up

1. Install it on the computer your chats are on. With WSL, that is inside WSL.

   ```sh
   tern plugin install github.com/camjac251/tern-plugins/phone-sync
   ```

2. Get [Tern for your phone](https://docs.stencil.so/tern/guides/mobile.html) and connect it to that computer: `tern remote pair` prints a code to scan.
3. On the phone, open [phone-sync.zip](https://github.com/camjac251/tern-plugins/releases/latest/download/phone-sync.zip). In the Files app, tap it to unpack it, and move the `phone-sync` folder to **On My iPhone › Tern › Plugins**.
4. Open Tern. It asks whether to copy the plugins of your computer.

After an update on the computer it asks again. To be asked right away, run **Phone Sync: Look for new plugins** from Tern's search.

## Is it safe?

> [!IMPORTANT]
> A plugin can type into every terminal your phone is connected to. Tern keeps the plugins of a computer off your phone for that reason, and Phone Sync gets around that. Use it with your own computer, not with one that other people can change.

- Nothing is copied before you tapped **Copy to this phone**, also for updates.
- It only ever uses the one computer you chose first, over Tern's encrypted connection.
- It writes exactly what you were asked about, and only the code of a plugin: its manifest, Luau and CSS.
- A plugin you put on the phone yourself stays as it is, and it never deletes anything. To remove a plugin, delete its folder in the Files app.

If you lose your phone, take its line out of `~/.ssh/authorized_keys` on the computer. That is how Tern lets it in.

> [!NOTE]
> So far this was tried with Tern's phone layout and a real remote connection on Linux, not on a phone itself.
