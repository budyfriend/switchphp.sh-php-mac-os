# switchphp.sh

Switch between PHP versions on macOS using Homebrew.

## Requirements

- macOS with [Homebrew](https://brew.sh/)
- Target PHP version already installed via Homebrew (e.g. `brew install php@8.3`)

## Usage

```bash
# Switch from a specific version to another
bash switchphp.sh <from_version> <to_version>

# Auto-detect current PHP version and switch to target
bash switchphp.sh <to_version>
```

### Examples

```bash
bash switchphp.sh 8.4 8.3   # switch from 8.4 to 8.3
bash switchphp.sh 8.3        # auto-detect current, switch to 8.3
```

## What It Does

1. Updates `~/.zshrc` and `~/.bash_profile` to reference the new PHP version
2. Removes pinned PHP paths from shell config so the active Homebrew link is used
3. Updates `/opt/homebrew/etc/httpd/httpd.conf` to load the correct `php_module`
4. Copies PHP config from an existing version if the target config dir is missing
5. Stops all running PHP services and unloads launchd plists
6. Force-kills any lingering `php-fpm` processes
7. Unlinks all installed PHP formulas, then links the target
8. Starts the target PHP service via `brew services`
9. Restarts Apache (`httpd` + `apachectl restart`)

## Options

| Environment variable   | Default | Description                                      |
|------------------------|---------|--------------------------------------------------|
| `USE_SPHP=1`           | `0`     | Also run `sphp <to_version>` if available        |
| `SKIP_APACHE_RESTART=1`| `0`     | Skip restarting Apache (useful in Docker/CI)     |

```bash
USE_SPHP=1 bash switchphp.sh 8.3
SKIP_APACHE_RESTART=1 bash switchphp.sh 8.3
```

## Notes

- Backup files are created automatically (e.g. `.zshrc.bak_20260804120000`) before any file is modified.
- The script requires `sudo` for `apachectl restart`. You will be prompted for your password unless passwordless sudo is configured.
- Only Homebrew-managed PHP installs are supported. Custom builds or NVM-style managers are not handled.
