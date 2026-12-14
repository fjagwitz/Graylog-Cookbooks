## Prepare Server System

Create a virtual machine:

- CPU Cores: at least 8
- Memory: at least 32 GB
- OS Storage: at least 300 GB available in [ **/var** ] as Docker Containers and Volumes usually require a significant amount of available space
- OPT Storage: at least 900 GB in [ **/opt** ] (depending on the amount of data you plan to Ingest over a defined timeframe)
- Operating System: Ubuntu LTS, Standard Setup without additional packages
- Configured IP-Address, DNS resolution and Access to the Internet
- Have an SSL certificate handy for the Web UI

_Heads-up_: If you are using the Proxmox Hypervisor, make sure you configure the CPU type [with AVX support](https://www.techtutorials.tv/sections/promox/proxmox-custom-cpus), otherwise you will observe MongoDB Containers being caught in a restart loop (see https://github.com/docker-library/mongo/issues/619). 

_Heads-up_: Make sure to work with **Memory Reservation** for your VM as you MUST avoid the hypervisor to use Graylog's Memory for other services. 

Depending on your setup, you might want to add hypervisor-specific guest tools and additional software required by organizational policy.

## Install Graylog

**Before** you start, make a **Snapshot** of your Ubuntu machine. The Installation Script stops on fatal errors and lists all non-fatal ones at the end (details in `~/graylog-installer.log` and `journalctl -t GRAYLOG-INSTALLER`). If it breaks, run it again to remove the traces of the failed installation, or **revert** the machine to the snapshot.

Get it from here:

    curl -sO https://raw.githubusercontent.com/fjagwitz/Graylog-Cookbooks/refs/heads/Graylog-7.2/01_Installation/install-graylog.sh && bash install-graylog.sh

The system is accessible via

- http(s)://ipaddress
- http(s)://hostname
- http(s)://fqdn

## Get a license

- Graylog Open: This system can be tested without a license but limited functionality (Graylog Open Features). Be aware of the legal constraints when it comes to processing PII data such as authentication logs and others, as Graylog Open does not provide an Audit Trail for administrator activities. 
- Graylog Enterprise and Graylog Security: You need a trial license (xGB/day, up to 14 days). Please get in touch with your local [Graylog Partner](https://cybercompare.com/de/providers/graylog-germany-gmbh/#provider-contact) to align on the Evaluation Process and keep your Cluster-ID (displayed after Installation has finished) at hand.  

## Folder Structure

The installation script will create a few folders and populate these with helpful content to understand the Graylog capabilities:

    /opt
        |
        |--/graylog
                |
                |--docker-compose.yaml
                |--graylog.env
                |--datanode.env
                |--.env
                |--your_graylog_credentials.txt
                |
                |--/archives -- (chown -R 1100:1100)
                |
                |--/assetdata
                |
                |--/backup
                |
                |--/certs
                |       |
                |       |--/root_ca
                |       |
                |       |--/input_tls -- (chown -R 1100:1100)
                |
                |--/contentpacks
                |
                |--/database -- (chown -R 999:999)
                |       |
                |       |--/datanode1
                |       |
                |       |--/datanode2
                |       |
                |       |--/datanode3
                |       |
                |       |--/warm_tier
                |
                |--/datalake -- (chown -R 1100:1100)
                |
                |--/logsamples
                |
                |--/lookuptables
                |
                |--/maxmind
                |
                |--/nginx1
                |     |
                |     |--nginx.conf
                |     |
                |     |--/templates
                |     |       |--http.conf.template
                |     |       |--stream.conf.template
                |     |
                |     |--ssl
                |         |--cert.crt
                |         |--cert.key
                |         |--cert.txt
                |
                |--/nginx2
                |     |--http.conf
                |     |--nginx.conf
                |
                |--/notifications -- (chown -R 1100:1100)
                |
                |--/prometheus
                |
                |--/samba
                |
                |--/sources
    

**/opt/graylog**:

- **/archives** _(must be owned by the user:group with the id 1100)_: this folder is used when the "ARCHIVE" feature (Enterprise) is tested. You can mount any remote storage to that folder.
- **/assetdata**: this folder is intended to store any type of Asset Collection you might have (e.g. Excel or CSV files). The Folder is accessible for Windows machines via Samba Share (credentials are the same as for the WebUI).
- **/backup**: this folder contains Graylog's configuration in a MongoDB database.
- **/certs/input_tls**: _(must be owned by the user:group with the id 1100)_: this folder contains the certificates that may be used for securing Inputs with TLS
- **/certs/root_ca**: in case you are working with self-signed Certificates, this folder should contain your Trusted Root Certificate; it will be picked up and made available to Graylog
- [**/contentpacks**](https://github.com/fjagwitz/Graylog-Cookbooks/tree/Graylog-7.2/01_Installation/compose/contentpacks): this folder contains Graylog Content Packs to pre-populate your Graylog Installation with a few Configurations in order to accelerate the process.
- **/database** _(must be owned by the user:group with the id 999)_: this folder contains Graylog's log data in an Opensearch database.
- **/datalake** _(must be owned by the user:group with the id 1100)_: this folder contains data that is prepared for requirement-driven ingestion (Data Routing). You can mount any remote storage to that folder.
-**/logsamples**: this folder is shared via Samba and can be used to drop any file with log information; it will be automatically read and sent to Graylog
- [**/lookuptables**](https://github.com/fjagwitz/Graylog-Cookbooks/tree/Graylog-7.2/01_Installation/compose/lookuptables): this folder contains a few lookuptables that can be used by Graylog Data Adapters. The Folder is accessible for Windows machines via Samba Share (credentials are the same as for the WebUI).
- **/maxmind**: this folder contains the GeoIP databases to be used by the Graylog Geo-Location Processor.
- [**/nginx1**](https://github.com/fjagwitz/Graylog-Cookbooks/tree/Graylog-7.2/01_Installation/compose/nginx1): this folder contains the nginx configuration files for the nginx container.
- **/nginx1/ssl**: this folder contains the nginx certificates for https connections.
- [**/nginx2**](https://github.com/fjagwitz/Graylog-Cookbooks/tree/Graylog-7.2/01_Installation/compose/nginx2): this folder contains the nginx configuration files for the internal nginx container within the Graylog Stack. It stores and provides lookup tables used with Graylog's _"DSV File from HTTP"_ adapter.
- **/notifications** _(must be owned by the user:group with the id 1100)_: this folder contains scripts being used when the "SCRIPT NOTIFICATION" feature (Enterprise) is tested.
- [**/prometheus**](https://github.com/fjagwitz/Graylog-Cookbooks/tree/Graylog-7.2/01_Installation/compose/prometheus): this folder contains configuration data to get metrics from Graylog to Grafana.
- **/samba**: this folder contains the configuration data for Samba, giving access to Graylog via SMB/CIFS
- [**/sources**](https://github.com/fjagwitz/Graylog-Cookbooks/tree/Graylog-7.2/01_Installation/compose/sources): this folder contains sources that help you getting started with Graylog. It is shared via Samba as **Graylog Useful Sources** (credentials are the same as for the WebUI).

## Windows Packages

The installer prepares two ready-to-use packages in `\\<fqdn>\Graylog Useful Sources`. Run the scripts as Administrator (right-click > _Run as administrator_); both accept `/quiet` for unattended use.

| Folder | Contents | Result |
|---|---|---|
| **Graylog_Sidecar** | Sidecar MSI, `sidecar.yml` (server URL, API token, evaluation tags), Filebeat/Winlogbeat standalone, NXLog CE MSI | `_install.cmd` installs NXLog CE and the Sidecar and starts the Sidecar; it picks up the Windows configurations of the content packs. `_uninstall.cmd` removes both. |
| **Graylog_Collector** | Collector MSI (SHA-256 verified), `collector-enrollment.conf` (endpoint and enrollment token) | `_install.cmd` installs the Collector unattended and enrolls it in the fleet **Evaluation: Windows Hosts** (Windows Event Log). `_uninstall.cmd` removes it including its enrollment state. |

Both packages use TLS without certificate verification, because the evaluation certificate is self-signed. Once a trusted certificate is in place, set `tls_skip_verify: false` in `sidecar.yml` and empty `ENROLLINSECURETLS` in `collector-enrollment.conf`. The Collector enrollment token is valid for 30 days; create a new one under _System > Collectors_ if needed. Both files contain secrets: keep the share restricted.

The Graylog host itself runs both agents as well: the Sidecar (tag `sidecar-self-monitoring`) and the Collector (fleet **Evaluation: Graylog Host**, systemd journal).

**Collector data (port 14401) does not go through nginx.** Graylog takes the `source` of collector messages from the TCP connection, and this input supports neither the PROXY protocol nor forwarded-for headers. Behind nginx every message would show the nginx container as source, so the port is published directly on `graylog1`. Trade-off: collector data is not load-balanced and goes to `graylog1` only; if `graylog1` is down, collectors keep retrying and buffer up to 64 MiB on disk each; anything beyond that is dropped. Enrollment and control traffic (`/v1/opamp`) still goes through nginx on port 443.

## Helper Scripts

The folder `/opt/graylog/scripts` is added to the `PATH` of all users:

- **Add-InputPort** / **Remove-InputPort** `"515 516"`: publish or remove additional input ports (TCP and UDP) through nginx; the new configuration is tested before it is activated.
- **Create-ConfigurationDump**: backs up the stack files and the MongoDB configuration to `/opt/graylog/backup` (runs daily, keeps 14 backups).
- **Restore-ConfigurationDump** `[archive]`: restores the latest (or the given) configuration backup.
- **Clear-GraylogDatabase**: deletes all log messages, keeps the configuration.
- **Update-GraylogContainers**: updates the Graylog containers node by node.
- **Reset-GraylogInstallation**: removes the complete installation and reboots.
- **Import-Assets**: imports machine assets from CSV files in `/opt/graylog/assetdata` (SMB share for asset data) into Graylog Security. Runs as root only (`sudo Import-Assets --dry-run` to test).

## Asset Import

The installer prepares **Import-Assets** completely:

- a role **Evaluation Asset Importer** with `asset:create`, `asset:edit`, `asset:delete`, plus `asset:read` and `graylog_security:read`, which every asset access needs (the script also reads assets to find the ones to update), and `system:read` for the script's connection check (`GET /api/system`, basic cluster information only)
- a Graylog service account **graylog-asset-import** with only this role; it is used solely through an API token (valid 730 days)
- `CFG_GRAYLOG_URL` (`http://localhost`: the script runs on the Graylog host and uses the local nginx) and `CFG_GRAYLOG_TOKEN` (the service account's token) written into the script, which is `root:root 0700` because it contains the token

Once the **Security license** is active, the post-installation runs the script once as a test and then schedules it every 15 minutes (`/etc/cron.d/graylog-import-assets`). Before that the asset API does not exist. Logs: `journalctl -t GRAYLOG-HELPER`, like all helper scripts.

### CSV files

Put the CSV files into the share **Graylog Asset Data** (`/opt/graylog/assetdata`); every `*.csv` file there is imported. **example_assets_import.txt** shows the format: copy it to a `.csv` file to import its example assets. The files can be edited by hand in Excel, Notepad or any other editor:

- The first line is the header; every other non-blank line is one asset. Comment lines are not supported.
- Any columns are accepted. The only rule: every asset needs an **AssetName** and an **IpAddress** or a **HostName** (or both); rows without them are skipped with a warning.
- Columns with a fixed place in the asset: `AssetName`, `IpAddress`, `HostName`, `MacAddress`, `Priority`, `Category`, `Owner`, `Description`, `MemberOf`, `DN`, `CountryCode`, `Country`, `City`, `Latitude`, `Longitude`, `Region`, `TimeZone` and `AssetId` (common other names such as `IP`, `FQDN`, `MAC` or `Groups` work too). **Every other column becomes a custom field**, named after the column (`Cost Center` → `cost_center`).
- Only fields that have a column in the file are set, changed or emptied. Everything else keeps its value in Graylog, so a file with only a few columns never wipes data that came from another file or was entered in Graylog.
- Delimiter (`;` `,` TAB `|`), encoding (UTF-8 with or without BOM, UTF-16, Windows-1252) and line endings are detected automatically. Quoting may be mixed; a value that contains the delimiter must be quoted.
- Several categories go into one `Category` cell, separated by `,` or `|`. Categories that don't exist yet in Graylog (Security > Assets > Config) are created automatically.
- Rows that contain only delimiters (Excel's empty rows) are ignored. A cell with a line break (Alt+Enter in Excel) is not supported: that row is skipped with a warning.
- Excel turns long numbers into `2,42208E+10` when saving; the script warns about such values. Format columns such as `InventoryNumber` or `SerialNumber` as **Text** in Excel.
- A file that was changed less than a minute ago is imported in the next run.

After an asset is created, the script writes its ID into the column **AssetId** (added if missing); rows with an AssetId are updated instead of created again. Only the AssetId values change: every other line and field keeps its exact text. The script checks the new content against the original before writing, keeps a backup (`<file>.bak.<timestamp>`, the newest 3 are kept) and restores it automatically if writing fails.

## Troubleshooting

Every function of the installer and of the helper scripts logs its result to syslog. Each line names the function chain it comes from and, for the installer, the installation step, e.g.

    [ERR] [install_graylog_sidecar>tag_sidecar_configurations>gl_api @ INSTALL GRAYLOG SIDECAR ON HOST] API GET http://localhost/api/sidecar/configurations - HTTP 500

| What | Command |
|---|---|
| Installer (base installation and hourly post-installation) | `journalctl -t GRAYLOG-INSTALLER` |
| Failures only | `journalctl -t GRAYLOG-INSTALLER -p err` |
| Step overview (start, result, duration) | `journalctl -t GRAYLOG-INSTALLER \| grep STEP` |
| Where a run stopped | `journalctl -t GRAYLOG-INSTALLER \| grep -E "RUN (FINISHED\|ABORTED)"` |
| Helper scripts | `journalctl -t GRAYLOG-HELPER` (add `-p err` for failures) |

The installer also writes the same lines, plus the output of `apt-get` and `docker compose`, to `~/graylog-installer.log` (`/root/graylog-installer.log` for the hourly post-installation). Passwords and tokens are never logged.

