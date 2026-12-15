package mcopt.unlock;

import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import net.fabricmc.loader.api.entrypoint.PreLaunchEntrypoint;

/** Loads libmcopt_unlock.dylib (render rate decoupled from the screen refresh rate) before the game starts. */
public final class UnlockLoader implements PreLaunchEntrypoint {
	@Override
	public void onPreLaunch() {
		if (System.getenv("MCOPT_UNLOCK_OFF") != null) return;
		try (InputStream in = UnlockLoader.class.getResourceAsStream("/natives/libmcopt_unlock.dylib")) {
			if (in == null) {
				System.err.println("mcopt-unlock: libmcopt_unlock.dylib is not in the jar");
				return;
			}
			Path dir = Files.createTempDirectory("mcunlock");
			Path file = dir.resolve("libmcopt_unlock.dylib");
			Files.copy(in, file, StandardCopyOption.REPLACE_EXISTING);
			System.load(file.toAbsolutePath().toString());
			System.out.println("mcopt-unlock: loaded " + file);
		} catch (Throwable t) {
			System.err.println("mcopt-unlock: could not load the dylib: " + t);
		}
	}
}
