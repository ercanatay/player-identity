#!/usr/bin/env python3
"""Single source of the localization keys (spec §18.2, §62, §63).

Sources:
  KEYS below                 key list + Turkish and English values
  tools/l10n/<lang>.json     the other 24 languages ({ "key": "value" })

Generates:
  PlayerIdentity/Core/L10nKey.swift
  PlayerIdentity/Resources/<lang>.lproj/Localizable.strings   (26 languages)
  PlayerIdentity/Resources/{tr,en}.lproj/{InfoPlist,AppShortcuts}.strings

Usage (from any directory):
  python3 tools/l10n_keys.py                       generate every file
  python3 tools/l10n_keys.py --check               verify sources and outputs, write nothing
  python3 tools/l10n_keys.py --add KEY --en TEXT --tr TEXT [--case NAME]
                                                   add a key; missing languages get the English
                                                   text as a placeholder ("translation needed")

Each entry: (swift case, key, Turkish value, English value). Turkish values are the
source texts (spec §10, §13.5, §14.3, §15.8, §17) and must stay verbatim.
"""
import argparse
import json
import os
import re
import sys

KEYS = [
    # App, menus, common actions
    ("appWindowTitle", "app.windowTitle", "Cybokron Oyuncu Kimlik Kartı", "Cybokron Player Identity"),
    ("actionRefresh", "action.refresh", "Yenile", "Refresh"),
    ("actionSave", "action.save", "Kaydet", "Save"),
    ("actionApply", "action.apply", "Uygula", "Apply"),
    ("actionFix", "action.fix", "Düzelt", "Fix"),
    ("actionCancel", "action.cancel", "Vazgeç", "Cancel"),
    ("actionOK", "action.ok", "Tamam", "OK"),
    ("actionCopy", "action.copy", "Kopyala", "Copy"),
    ("actionCopied", "action.copied", "Kopyalandı", "Copied"),
    ("actionClose", "action.close", "Kapat", "Close"),
    ("actionDelete", "action.delete", "Sil", "Delete"),
    ("actionEdit", "action.edit", "Düzenle", "Edit"),
    ("actionAdd", "action.add", "Ekle", "Add"),
    ("actionStart", "action.start", "Başlat", "Start"),
    ("actionRetry", "action.retry", "Yeniden dene", "Try Again"),
    ("actionRecheck", "action.recheck", "Yeniden kontrol et", "Check Again"),
    ("actionAbort", "action.abort", "İptal", "Cancel"),
    ("helpRefresh", "help.refresh", "Yenile (⌘R)", "Refresh (⌘R)"),
    ("helpSave", "help.save", "Kaydet (⌘S)", "Save (⌘S)"),
    ("helpApply", "help.apply", "Uygula (⌘⏎)", "Apply (⌘⏎)"),

    # Quit confirmation
    ("quitTitle", "quit.title", "Kaydetmeden çık?", "Quit without saving?"),
    ("quitMessage", "quit.message", "Kaydedilmemiş değişiklikler kaybolacak.", "Unsaved changes will be lost."),
    ("quitConfirm", "quit.confirm", "Kaydetmeden Çık", "Quit Without Saving"),

    # Status (§7.4)
    ("statusGreenTitle", "status.green.title", "Tümü tamam", "All good"),
    ("statusOrangeTitle", "status.orange.title", "Dikkat", "Attention"),
    ("statusRedTitle", "status.red.title", "Kritik hata", "Critical error"),

    # Top bar
    ("topbarWhatToDo", "topbar.whatToDo", "Ne yapmalı?", "What to do?"),
    ("topbarChecking", "topbar.checking", "Kontrol ediliyor…", "Checking…"),
    ("topbarNotChecked", "topbar.notChecked", "Henüz kontrol edilmedi", "Not checked yet"),
    ("topbarLastCheck", "topbar.lastCheck", "Son kontrol: %@", "Last check: %@"),
    ("topbarUnsaved", "topbar.unsaved", "Kaydedilmedi", "Unsaved"),

    # Alerts
    ("alertNewNameTitle", "alert.newName.title", "Yeni ad", "New name"),
    ("alertManualModelTitle", "alert.manualModel.title", "Model adı", "Model name"),
    ("alertSaveFailedTitle", "alert.saveFailed.title", "Kayıt yazılamadı", "Could not save the record"),
    ("saveFailed", "save.failed", "Kayıt yazılamadı: %@", "Could not save the record: %@"),
    ("saveBusy", "save.busy", "Bir veri işlemi (geri yükleme veya silme) sürerken kayıt yazılamaz.", "The record can't be saved while a data operation (restore or erase) is running."),

    # Profile card
    ("profileTitle", "profile.title", "Profil", "Profile"),
    ("profileName", "profile.name", "Kullanıcı adı", "Player name"),
    ("profileModel", "profile.model", "Oyuncu modeli", "Player model"),
    ("profileNewName", "profile.newName", "Yeni ad…", "New name…"),
    ("profileRawID", "profile.rawID", "Ham kimlik", "Raw identity"),
    ("profileIdentitySource", "profile.identitySource", "Kimlik kaynağı", "Identity source"),
    ("profileGamedir", "profile.gamedir", "Gamedir", "Gamedir"),
    ("profileNoGamedir", "profile.noGamedir", "Gamedir bulunamadı", "No gamedir found"),
    ("profileDataRoot", "profile.dataRoot", "Veri kökü", "Data root"),
    ("profileChooseFolder", "profile.chooseFolder", "Klasör Seç…", "Choose Folder…"),
    ("profilePanelPrompt", "profile.panel.prompt", "Seç", "Choose"),
    ("profilePanelMessage", "profile.panel.message", "Oyun veri kökü klasörünü seçin", "Choose the game data root folder"),
    ("profileSourceConfig", "profile.source.config", "config.cfg", "config.cfg"),
    ("profileSourceUserconfig", "profile.source.userconfig", "userconfig.cfg (config.cfg'yi ezer)", "userconfig.cfg (overrides config.cfg)"),
    ("profileApplied", "profile.applied", "Uygulandı · %@", "Applied · %@"),
    ("profileModelCurrent", "profile.model.current", "%@ (mevcut)", "%@ (current)"),
    ("profileModelManualEntry", "profile.model.manualEntry", "Elle gir…", "Enter manually…"),

    # Name/model editing (§15.8)
    ("editNameInvalid", "edit.nameInvalid", "Kullanıcı adı 1–31 karakter olmalı; tırnak ve satır sonu kullanılamaz.", "The player name must be 1–31 characters; quotes and line breaks are not allowed."),
    ("editModelInvalid", "edit.modelInvalid", "Model adı yalnız harf, rakam, alt çizgi ve tire içerebilir.", "The model name may only contain letters, digits, underscores and hyphens."),
    ("editGameRunning", "edit.gameRunning", "Oyun açık. Değişiklikler çıkışta ezilir; önce oyunu kapatın.", "The game is running. Changes would be overwritten when it quits; close the game first."),
    ("editWriteFailed", "edit.writeFailed", "Dosya yazılamadı. Yedekten geri yüklemek için tekrar deneyin.", "Could not write the file. Try again to restore from the backup."),
    ("editConfigMissing", "edit.configMissing", "config.cfg bulunamadı; seçili gamedir doğru mu?", "config.cfg not found; is the selected gamedir correct?"),

    # Network card
    ("networkTitle", "network.title", "Ağ", "Network"),
    ("networkPublicIP", "network.publicIP", "Genel IP", "Public IP"),
    ("networkUnavailable", "network.unavailable", "Alınamadı", "Unavailable"),
    ("networkRange", "network.range", "Aralık", "Range"),
    ("networkRangeValue", "network.range.value", "Aralık: %@ · %@", "Range: %@ · %@"),
    ("networkLocalIPs", "network.localIPs", "Yerel IP'ler", "Local IPs"),

    # Servers
    ("serversTitle", "servers.title", "Sunucular", "Servers"),
    ("serversEmpty", "servers.empty", "Henüz sunucu eklenmedi", "No servers added yet"),
    ("serverAdd", "server.add", "Sunucu Ekle", "Add Server"),
    ("serverEditTitle", "server.edit.title", "Sunucuyu Düzenle", "Edit Server"),
    ("serverNotChecked", "server.notChecked", "Kontrol edilmedi", "Not checked"),
    ("serverCopyHint", "server.copyHint", "Kopyalamak için tıklayın", "Click to copy"),
    ("serverFormLabel", "server.form.label", "Etiket", "Label"),
    ("serverFormHost", "server.form.host", "Host (IP veya alan adı)", "Host (IP or domain name)"),
    ("serverFormPort", "server.form.port", "Port", "Port"),
    ("serverProblemLabelEmpty", "server.problem.labelEmpty", "Etiket boş olamaz.", "Label cannot be empty."),
    ("serverProblemHostEmpty", "server.problem.hostEmpty", "Host boş olamaz.", "Host cannot be empty."),
    ("serverProblemPortInvalid", "server.problem.portInvalid", "Port 1–65535 arasında bir sayı olmalı.", "Port must be a number between 1 and 65535."),

    # Server import (§50)
    ("serverImportMenu", "server.import.menu", "URL'den / toplu ekle…", "Add from URL / Bulk…"),
    ("serverImportTitle", "server.import.title", "URL'den / toplu sunucu ekle", "Add Servers from URL / Bulk"),
    ("serverImportHint", "server.import.hint", "Her satıra veya virgülden sonra bir kayıt yazın: host:port, GameTracker bağlantısı veya steam://connect/… (en fazla 100). Port yoksa 27015 kullanılır.", "One entry per line or comma: host:port, a GameTracker link or steam://connect/… (up to 100). Without a port, 27015 is used."),
    ("serverImportInput", "server.import.input", "Sunucu listesi", "Server list"),
    ("serverImportParse", "server.import.parse", "Ayrıştır", "Parse"),
    ("serverImportPreview", "server.import.preview", "Önizleme", "Preview"),
    ("serverImportExists", "server.import.exists", "zaten var", "already added"),
    ("serverImportSelect", "server.import.select", "Ekle: %@", "Add %@"),
    ("serverImportAddCount", "server.import.addCount", "Ekle (%@)", "Add (%@)"),
    ("serverImportInvalidTitle", "server.import.invalidTitle", "Geçersiz satırlar (%@)", "Invalid lines (%@)"),
    ("serverImportInvalidLine", "server.import.invalidLine", "%@. kayıt: %@", "Entry %@: %@"),
    ("serverImportNothing", "server.import.nothing", "Geçerli kayıt bulunamadı.", "No valid entries found."),
    ("serverImportOverflow", "server.import.overflow", "En fazla 100 kayıt işlenir; %@ kayıt yok sayıldı.", "At most 100 entries are processed; %@ were ignored."),
    ("serverImportDuplicates", "server.import.duplicates", "%@ yinelenen kayıt tekilleştirildi.", "%@ repeated entries were merged."),
    ("serverImportReasonUnsupported", "server.import.reason.unsupported", "Desteklenmeyen bağlantı biçimi.", "Unsupported link format."),
    ("serverImportReasonIPv6", "server.import.reason.ipv6", "IPv6 adresi köşeli parantezle yazılmalı: [adres]:port.", "IPv6 addresses need brackets: [address]:port."),
    # §53 playeridentity://add links
    ("serverLinkTitle", "server.link.title", "Bağlantıdan sunucu ekleme", "Add Servers from Link"),
    ("serverLinkAdded", "server.link.added", "%@ sunucu eklendi (Kaydedilmedi).", "%@ servers added (unsaved)."),
    ("serverLinkExisting", "server.link.existing", "%@ sunucu zaten listede.", "%@ servers were already in the list."),
    ("serverLinkErrorScheme", "server.link.error.scheme", "Desteklenmeyen bağlantı: %@", "Unsupported link: %@"),
    ("serverLinkErrorAction", "server.link.error.action", "Bilinmeyen bağlantı işlemi: %@", "Unknown link action: %@"),
    ("serverLinkErrorNoHost", "server.link.error.noHost", "Bağlantıda sunucu adresi (host) yok.", "The link has no server address (host)."),
    ("serverLinkBusy", "server.link.busy", "Bir veri işlemi sürerken bağlantıdan sunucu eklenemez; işlem bitince tekrar deneyin.", "Servers can't be added from a link while a data operation is running; try again when it is done."),

    # Reasons
    ("reasonsTitle", "reasons.title", "Gerekçeler", "Reasons"),

    # Settings
    ("settingsBanCheck", "settings.banCheck", "Ban kontrolü", "Ban check"),

    # Messages (§10, derived §7.2 texts, §13.5)
    ("errorIdentityMissing", "error.identityMissing", "Kimlik dosyası bulunamadı. Oyun bir kez açıldıktan sonra tekrar deneyin.", "Identity file not found. Try again after launching the game once."),
    ("errorIdentityInvalid", "error.identityInvalid", "Kimlik dosyası geçersiz: 16 karakterlik hex bekleniyordu.", "Identity file is invalid: expected 16 hex characters."),
    ("errorPublicIPFailed", "error.publicIPFailed", "Genel IP alınamadı. İnternet bağlantısını kontrol edin.", "Could not get the public IP. Check your internet connection."),
    ("errorSnapshotMissing", "error.snapshotMissing", "Kayıt yok. Doğrulama için Kaydet'e basın.", "No record. Press Save to enable verification."),
    ("errorSnapshotCorrupt", "error.snapshotCorrupt", "Kayıt dosyası okunamadı; yeni kayıt oluşturabilirsiniz.", "The record file could not be read; you can create a new record."),
    ("errorRawIDZero", "error.rawIDZero", "Kimlik donanımdan türetilmemiş (paylaşımlı kimlik).", "The identity is not derived from hardware (shared identity)."),
    ("errorNameChanged", "error.nameChanged", "Kullanıcı adı kayıttan farklı.", "The player name differs from the record."),
    ("errorModelChanged", "error.modelChanged", "Oyuncu modeli kayıttan farklı.", "The player model differs from the record."),
    ("errorPublicIPChanged", "error.publicIPChanged", "Genel IP kayıttan farklı.", "The public IP differs from the record."),
    ("errorLanIPChanged", "error.lanIPChanged", "Yerel IP listesi kayıttan farklı.", "The local IP list differs from the record."),
    ("errorServerCIDChanged", "error.serverCIDChanged", "Sunucu CID'si kayıttan farklı.", "The server CID differs from the record."),
    ("errorInvalidHost", "error.invalidHost", "Sunucu adresi geçersiz.", "Invalid server address."),
    ("errorLanIPMissing", "error.lanIPMissing", "Yerel IP bulunamadı.", "No local IP found."),
    ("errorNameEmpty", "error.nameEmpty", "Kullanıcı adı boş.", "The player name is empty."),
    ("errorModelEmpty", "error.modelEmpty", "Oyuncu modeli boş.", "The player model is empty."),
    ("errorIPBanned", "error.ipBanned", "Sunucu bu IP'yi banlamış.", "The server has banned this IP."),
    ("errorCIDBanned", "error.cidBanned", "Sunucu bu CID'yi banlamış.", "The server has banned this CID."),
    ("errorUnreachable", "error.unreachable", "Sunucuya erişilemedi (yanıt yok).", "The server could not be reached (no reply)."),
    ("errorBanUnknown", "error.banUnknown", "Ban durumu belirlenemedi.", "The ban status could not be determined."),
    ("errorCIDNotApplicable", "error.cidNotApplicable", "CID kontrolü bu sunucuda uygulanamaz.", "The CID check does not apply to this server."),

    # Suggestions (§14.3, derived texts for §7.2 codes)
    ("suggestionIPBanned", "suggestion.ipBanned", "IP'nizi değiştirin: modemi/routerı 5 dakika kapatıp açın; IP değişmezse VPN kullanın. Ban süreli olabilir, birkaç saat sonra tekrar deneyin. Kalıcıysa sunucu yöneticisinden kaldırmasını isteyin.", "Change your IP: turn the modem/router off for 5 minutes and back on; if the IP does not change, use a VPN. The ban may be temporary, so try again in a few hours. If it is permanent, ask the server admin to remove it."),
    ("suggestionCIDBanned", "suggestion.cidBanned", "IP değiştirmek yetmez, bu CID (authid) engelli. Sunucu yöneticisinden kaldırmasını isteyin. Bu kimlik bu makinede paylaşımlı üretildiği için başka bir istemcinin banı da size yansıyabilir.", "Changing the IP is not enough; this CID (authid) is blocked. Ask the server admin to remove it. Because this identity is generated as shared on this machine, another client's ban may also affect you."),
    ("suggestionUnreachable", "suggestion.unreachable", "Sunucu kapalı olabilir veya UDP erişimi engellenmiştir. GameTracker sayfasından sunucunun canlı olduğunu doğrulayın; güvenlik duvarı/VPN'yi kontrol edin.", "The server may be down or UDP access may be blocked. Confirm on its GameTracker page that the server is online; check your firewall/VPN."),
    ("suggestionBanUnknown", "suggestion.banUnknown", "Sunucu bu tür sorgulara yanıt vermiyor olabilir. Birkaç dakika sonra Yenile'ye basın; sorun sürerse sunucu yöneticisine danışın.", "The server may not answer this kind of query. Press Refresh in a few minutes; if the problem persists, contact the server admin."),
    ("suggestionCIDNotApplicable", "suggestion.cidNotApplicable", "Bu sunucu eski oyun protokolünü kullanıyor; CID banı burada test edilemez. IP ban sonucu geçerlidir.", "This server uses the old game protocol; a CID ban cannot be tested here. The IP ban result is valid."),
    ("suggestionIdentityMissing", "suggestion.identityMissing", "Oyunu bir kez başlatıp kapatın; kimlik dosyası otomatik oluşur, sonra Yenile'ye basın.", "Launch and quit the game once; the identity file is created automatically. Then press Refresh."),
    ("suggestionIdentityInvalid", "suggestion.identityInvalid", "Kimlik dosyası bozulmuş. Dosyayı silin, oyunu bir kez açıp kapatın; yeniden oluşturulur.", "The identity file is corrupt. Delete it, then launch and quit the game once; it will be recreated."),
    ("suggestionPublicIPFailed", "suggestion.publicIPFailed", "İnternet bağlantısını kontrol edin. VPN/güvenlik duvarı bu isteği engelliyor olabilir.", "Check your internet connection. A VPN/firewall may be blocking this request."),
    ("suggestionSnapshotMissing", "suggestion.snapshotMissing", "Doğrulama yapılabilmesi için Kaydet'e basarak referans kaydı oluşturun.", "Press Save to create a reference record so verification can run."),
    ("suggestionSnapshotCorrupt", "suggestion.snapshotCorrupt", "Kayıt dosyası okunamıyor. Kaydet'e basarak yeni kayıt oluşturun.", "The record file cannot be read. Press Save to create a new record."),
    ("suggestionRawIDZero", "suggestion.rawIDZero", "Bu sürümde beklenen durum: kimlik donanımdan üretilmiyor. Ban riski taşır, çünkü aynı CID tüm benzer kurulumlarda geçerli.", "Expected in this version: the identity is not generated from hardware. This carries a ban risk, because the same CID is valid on all similar installations."),
    ("suggestionNameChanged", "suggestion.nameChanged", "Oyundaki isim değişmiş. Bilinçli yaptıysanız Kaydet'e basın, aksi hâlde oyun ayarlarını kontrol edin.", "The in-game name has changed. If you did this on purpose, press Save; otherwise check the game settings."),
    ("suggestionModelChanged", "suggestion.modelChanged", "Oyuncu modeli değişmiş. Bilinçli yaptıysanız Kaydet'e basın.", "The player model has changed. If you did this on purpose, press Save."),
    ("suggestionPublicIPChanged", "suggestion.publicIPChanged", "IP'niz değişmiş (dinamik IP'de normal). Doğru değer buysa Kaydet'e basın.", "Your IP has changed (normal with a dynamic IP). If this is the correct value, press Save."),
    ("suggestionLanIPChanged", "suggestion.lanIPChanged", "Yerel ağ değişmiş (Wi-Fi/Ethernet geçişi olabilir). Bilinçliyse Kaydet'e basın.", "The local network has changed (possibly a Wi-Fi/Ethernet switch). If intended, press Save."),
    ("suggestionServerCIDChanged", "suggestion.serverCIDChanged", "Sunucu CID'si kayıttan farklı; kimlik kaynağı değişmiş olabilir. Yenile'den sonra Kaydet'e basın.", "The server CID differs from the record; the identity source may have changed. Press Save after Refresh."),
    ("suggestionInvalidHost", "suggestion.invalidHost", "Adresi IP:port biçiminde girin (örn. 192.0.2.10:27015).", "Enter the address as IP:port (e.g. 192.0.2.10:27015)."),
    ("suggestionLanIPMissing", "suggestion.lanIPMissing", "Ağ bağlantısını (Wi-Fi/Ethernet) kontrol edin, sonra Yenile'ye basın.", "Check the network connection (Wi-Fi/Ethernet), then press Refresh."),
    ("suggestionNameEmpty", "suggestion.nameEmpty", "Oyunda bir oyuncu adı belirleyin, oyunu kapatıp Yenile'ye basın.", "Set a player name in the game, quit the game and press Refresh."),
    ("suggestionModelEmpty", "suggestion.modelEmpty", "Oyunda bir oyuncu modeli seçin, oyunu kapatıp Yenile'ye basın.", "Choose a player model in the game, quit the game and press Refresh."),

    # Ban column (§13.3)
    ("banStatusIPBanned", "ban.status.ipBanned", "IP ban", "IP ban"),
    ("banStatusCIDBanned", "ban.status.cidBanned", "CID ban", "CID ban"),
    ("banStatusNoBlock", "ban.status.noBlock", "Engel yok", "No block"),
    ("banStatusUnreachable", "ban.status.unreachable", "Erişilemiyor", "Unreachable"),
    ("banStatusUnknown", "ban.status.unknown", "Belirsiz", "Unknown"),
    ("banUnverified", "ban.unverified", "Ban türü doğrulanamadı (plugin/SQL olabilir)", "Ban type unverified (may be plugin/SQL)"),

    # Accessibility
    ("a11yBan", "a11y.ban", "Ban: %@", "Ban: %@"),
    ("a11yReason", "a11y.reason", "%@: %@", "%@: %@"),
    ("a11yProfileName", "a11y.profile.name", "Kullanıcı adı: %@", "Player name: %@"),
    ("a11yProfileModel", "a11y.profile.model", "Oyuncu modeli: %@", "Player model: %@"),
    ("a11yPreviewImage", "a11y.preview.image", "Model önizlemesi: %@", "Model preview: %@"),
    ("a11yPreviewPlaceholder", "a11y.preview.placeholder", "Model önizlemesi yok: %@", "No model preview: %@"),
    ("a11yPreviewLoading", "a11y.preview.loading", "Model önizlemesi yükleniyor: %@", "Loading model preview: %@"),

    # Fix sheet (§17)
    ("fixTitleIPBan", "fix.title.ipBan", "IP banını düzelt", "Fix IP ban"),
    ("fixTitleCIDBan", "fix.title.cidBan", "CID banı", "CID ban"),
    ("fixTitleUnreachable", "fix.title.unreachable", "Sunucuya erişilemiyor", "Server unreachable"),
    ("fixCurrentIP", "fix.currentIP", "Mevcut genel IP", "Current public IP"),
    ("fixStepsTitle", "fix.steps.title", "Yapılacaklar", "Steps"),
    ("fixIPBanStep1", "fix.ipBan.step1", "Mevcut genel IP kaydedilir.", "The current public IP is recorded."),
    ("fixIPBanStep2", "fix.ipBan.step2", "Varsayılan ağ arayüzü bulunur (route get default).", "The default network interface is found (route get default)."),
    ("fixIPBanStep3", "fix.ipBan.step3", "Wi-Fi ise Wi-Fi 3 sn kapatılıp açılır; Ethernet ise DHCP yenilenir (macOS yönetici onayı ister).", "On Wi-Fi, Wi-Fi is turned off for 3 s and back on; on Ethernet, DHCP is renewed (macOS asks for administrator approval)."),
    ("fixIPBanStep4", "fix.ipBan.step4", "Ağ en çok 45 sn beklenir; yeni genel IP alınır.", "The app waits up to 45 s for the network; the new public IP is fetched."),
    ("fixIPBanStep5", "fix.ipBan.step5", "IP değiştiyse bu sunucu için ban yeniden kontrol edilir.", "If the IP changed, the ban is checked again for this server."),
    ("fixOutage", "fix.outage", "Tahmini kesinti: 5–20 sn.", "Estimated outage: 5–20 s."),
    ("fixRisk", "fix.risk", "Risk: IP değişimi garanti değildir; ISS statik IP, CGNAT veya router PPPoE oturumu IP'yi koruyabilir. Kesinti sırasında diğer bağlantılar kopabilir. Yönetici parolası yalnız macOS diyaloğunda istenir; uygulama parolayı görmez ve saklamaz.", "Risk: an IP change is not guaranteed; a static IP from your ISP, CGNAT or the router's PPPoE session may keep the IP. Other connections may drop during the outage. The administrator password is only requested in the macOS dialog; the app never sees or stores it."),
    ("fixOpenRouter", "fix.openRouter", "Router arayüzünü aç", "Open Router Page"),
    ("fixSuggestionsTitle", "fix.suggestions.title", "Öneriler", "Suggestions"),
    ("fixPossibleCausesTitle", "fix.possibleCauses.title", "Olası nedenler", "Possible causes"),
    ("fixCIDBanExplanation", "fix.cidBan.explanation", "CID banı yerel olarak kaldırılamaz; ban sunucu tarafındadır. Yöneticinin doğru sistemi temizlemesi için aşağıdaki itiraz metnini gönderin.", "A CID ban cannot be removed locally; the ban is on the server side. Send the appeal text below so the admin can clear the right system."),
    ("fixCopyAppeal", "fix.copyAppeal", "Unban mesajını kopyala", "Copy Unban Message"),
    ("fixOpenServerPage", "fix.openServerPage", "Sunucu sayfasını aç", "Open Server Page"),
    ("fixContactAdmin", "fix.contactAdmin", "Yöneticiye ulaş: %@", "Contact the admin: %@"),
    ("fixProgressRenewingIP", "fix.progress.renewingIP", "IP yenileniyor…", "Renewing IP…"),
    ("fixProgressWaitingForNetwork", "fix.progress.waitingForNetwork", "Ağ bekleniyor…", "Waiting for the network…"),
    ("fixProgressRechecking", "fix.progress.rechecking", "Yeniden kontrol ediliyor…", "Checking again…"),
    ("fixFailurePublicIPUnavailable", "fix.failure.publicIPUnavailable", "Genel IP alınamadı; düzeltme başlatılmadı.", "Could not get the public IP; the fix was not started."),
    ("fixFailureNoDefaultRoute", "fix.failure.noDefaultRoute", "Varsayılan ağ arayüzü bulunamadı; düzeltme başlatılmadı.", "No default network interface found; the fix was not started."),
    ("fixFailureCommandFailed", "fix.failure.commandFailed", "Ağ komutu başarısız oldu. Arayüz açık bırakıldı.", "A network command failed. The interface was left up."),
    ("fixFailureAdminDeclined", "fix.failure.adminDeclined", "Yönetici onayı verilmedi veya DHCP yenilenemedi.", "Administrator approval was not given or DHCP could not be renewed."),
    ("fixOutcomeResolved", "fix.outcome.resolved", "Çözüldü: IP değişti (%@ → %@), ban kalktı.", "Resolved: the IP changed (%@ → %@), the ban is lifted."),
    ("fixOutcomeStillBanned", "fix.outcome.stillBanned", "Yeni IP de banlı olabilir (subnet/aralık banı) veya sunucu tüm aralığı engelliyor.", "The new IP may be banned too (subnet/range ban), or the server blocks the whole range."),
    ("fixOutcomeRangeBanned", "fix.outcome.rangeBanned", "IP aralığı banı (%@)", "IP range ban (%@)"),
    ("fixOutcomeIPUnchanged", "fix.outcome.ipUnchanged", "IP değişmedi.", "The IP did not change."),
    ("fixOutcomeChangedCIDBanned", "fix.outcome.changedCIDBanned", "IP değişti (%@ → %@); IP engeli görünmüyor ama sunucu CID'yi banlamış.", "The IP changed (%@ → %@); there is no IP block, but the server has banned the CID."),
    ("fixOutcomeChangedUnverified", "fix.outcome.changedUnverified", "IP değişti (%@ → %@); ban durumu doğrulanamadı.", "The IP changed (%@ → %@); the ban status could not be verified."),
    ("fixOutcomeNetworkTimeout", "fix.outcome.networkTimeout", "Ağ 45 sn içinde geri gelmedi. Arayüz açık bırakıldı; bağlantıyı kontrol edin.", "The network did not come back within 45 s. The interface was left up; check your connection."),
    ("fixOutcomeCancelled", "fix.outcome.cancelled", "Düzeltme iptal edildi. Arayüz açık bırakıldı.", "The fix was cancelled. The interface was left up."),
    ("fixUnchangedStep1", "fix.unchanged.step1", "Router arayüzünü açın; oradan PPPoE/WAN bağlantısını yeniden kurun.", "Open the router admin page and reconnect the PPPoE/WAN connection there."),
    ("fixUnchangedStep2", "fix.unchanged.step2", "VPN kullanın.", "Use a VPN."),
    ("fixUnchangedStep3", "fix.unchanged.step3", "Ban süreli olabilir: birkaç saat sonra yeniden deneyin.", "The ban may be temporary: try again in a few hours."),
    ("fixRangeBannedSuggestion1", "fix.rangeBanned.suggestion1", "IP yenilemek işe yaramaz; aynı aralıktasınız.", "Renewing the IP will not help; you are in the same range."),
    ("fixRangeBannedSuggestion2", "fix.rangeBanned.suggestion2", "Farklı ağ dene: mobil hotspot (tethering) veya çıkışı farklı aralıkta olan VPN.", "Try a different network: a mobile hotspot (tethering) or a VPN whose exit is in a different range."),
    ("fixRangeBannedSuggestion3", "fix.rangeBanned.suggestion3", "Sunucu yöneticisinden aralık banını kaldırmasını iste (itiraz metni aralık bilgisini içerir).", "Ask the server admin to remove the range ban (the appeal text includes the range)."),
    ("fixOutOfRange", "fix.outOfRange", "Yeni IP de banlı; aralık dışı olduğu için CID/plugin banı olabilir.", "The new IP is banned too; since it is outside the range, this may be a CID/plugin ban."),
    ("fixStillBannedCause1", "fix.stillBanned.cause1", "Aralık/subnet banı (IP banları kabadır, CGNAT havuzunu bile yakalayabilir).", "Range/subnet ban (IP bans are coarse and can even catch a CGNAT pool)."),
    ("fixStillBannedCause2", "fix.stillBanned.cause2", "Plugin/SQL banı (IP'den bağımsız).", "Plugin/SQL ban (independent of the IP)."),
    ("fixStillBannedCause3", "fix.stillBanned.cause3", "sv_filterban davranışı.", "sv_filterban behavior."),
    ("fixLocked", "fix.locked", "Başka bir düzeltme sürüyor veya son 60 sn içinde yapıldı; biraz sonra tekrar deneyin.", "Another fix is running or one ran in the last 60 s; try again shortly."),
    ("fixBanCheckDisabled", "fix.banCheckDisabled", "Ban kontrolü Ayarlar'da kapalı; yeniden kontrol yapılmadı.", "The ban check is turned off in Settings; no recheck was made."),
    ("fixRecheckThrottled", "fix.recheckThrottled", "Bu sunucu son 10 sn içinde kontrol edildi; biraz sonra tekrar deneyin.", "This server was checked in the last 10 s; try again shortly."),
    ("fixRecheckResult", "fix.recheckResult", "Yeniden kontrol: %@ · %@", "Recheck: %@ · %@"),

    # Appeal text (§17.9.1, §17.10.4)
    ("appealUnknown", "appeal.unknown", "bilinmiyor", "unknown"),
    ("appealGreeting", "appeal.greeting", "Merhaba, yanlışlıkla banlandım, kaldırır mısınız?", "Hello, I think I was banned by mistake. Could you please remove the ban?"),
    ("appealServer", "appeal.server", "Sunucu: %@ (%@:%@)", "Server: %@ (%@:%@)"),
    ("appealCheckedAt", "appeal.checkedAt", "Kontrol zamanı: %@ (yerel) / %@ (UTC)", "Check time: %@ (local) / %@ (UTC)"),
    ("appealPlayerName", "appeal.playerName", "Oyuncu adı: %@", "Player name: %@"),
    ("appealCID", "appeal.cid", "CID (uuid): %@", "CID (uuid): %@"),
    ("appealPublicIP", "appeal.publicIP", "Çıkış IP'si: %@", "Egress IP: %@"),
    ("appealClient", "appeal.client", "İstemci: Xash3D FWGS, protokol 49, gamedir %@", "Client: Xash3D FWGS, protocol 49, gamedir %@"),
    ("appealServerReply", "appeal.serverReply", "Sunucu cevabı: %@", "Server reply: %@"),
    ("appealCheckType", "appeal.checkType", "Kontrol türü: %@", "Check type: %@"),
    ("appealCheckTypeEngineIP", "appeal.checkType.engineIP", "engine IP (getchallenge)", "engine IP (getchallenge)"),
    ("appealCheckTypeEngineCID", "appeal.checkType.engineCID", "engine CID (connect 49)", "engine CID (connect 49)"),
    ("appealCheckTypeUnknown", "appeal.checkType.unknown", "bilinmiyor (plugin/SQL olabilir)", "unknown (may be plugin/SQL)"),
    ("appealRangeBan", "appeal.rangeBan", "Muhtemel aralık banı: %@ (eski IP: %@, yeni IP: %@)", "Possible range ban: %@ (old IP: %@, new IP: %@)"),
    ("appealRangeBanHint", "appeal.rangeBan.hint", "Lütfen listip çıktısında bu aralığa ait bir girdi arayın (ör. %@).", "Please look for an entry covering this range in the listip output (e.g. %@)."),
    ("appealTimedBan", "appeal.timedBan", "Ban süreliyse bitiş zamanını ve gerekçesini paylaşabilir misiniz?", "If the ban is temporary, could you share when it ends and the reason?"),
    ("appealChecklistTitle", "appeal.checklist.title", "Yönetici için kontrol listesi:", "Checklist for the admin:"),
    ("appealChecklistFind", "appeal.checklist.find", "listid ve listip ile kaydı bulun.", "Find the entry with listid and listip."),
    ("appealChecklistRemoveid", "appeal.checklist.removeid", "Motor ID banı ise: removeid <id> + writeid.", "Engine ID ban: removeid <id> + writeid."),
    ("appealChecklistRemoveip", "appeal.checklist.removeip", "Motor IP banı ise: removeip <ip> + writeip.", "Engine IP ban: removeip <ip> + writeip."),
    ("appealChecklistAmxx", "appeal.checklist.amxx", "AMXX ise: amx_unban <ip> (yalnız IP) veya ban-manager menüsü.", "AMXX: amx_unban <ip> (IP only) or the ban manager menu."),
    ("appealChecklistSQL", "appeal.checklist.sql", "SQL/AMXBans ise: panelden/DB'den silin.", "SQL/AMXBans: delete it from the panel/DB."),
    ("appealChecklistFilterban", "appeal.checklist.filterban", "sv_filterban değerini kontrol edin.", "Check the sv_filterban value."),
    ("appealChecklistRestart", "appeal.checklist.restart", "Sunucuyu yeniden başlatın, listid/listip ile doğrulayın ve oyuncuyu tekrar bağlanmaya çağırın.", "Restart the server, verify with listid/listip and ask the player to reconnect."),

    # Server row details (§20, §21)
    ("serverResolving", "server.resolving", "çözülüyor…", "resolving…"),
    ("serverResolveNotFound", "server.resolve.notFound", "ad bulunamadı", "name not found"),
    ("serverResolveNetwork", "server.resolve.network", "DNS hatası (ağ)", "DNS error (network)"),
    ("serverInfoPing", "server.info.ping", "%@ ms", "%@ ms"),

    # History window (§22)
    ("historyTitle", "history.title", "Geçmiş", "History"),
    ("historyEmpty", "history.empty", "Henüz kayıt yok", "No entries yet"),
    ("historyEmptyFiltered", "history.emptyFiltered", "Bu filtreye uyan kayıt yok", "No entries match this filter"),
    ("historyFilterKind", "history.filter.kind", "Tür", "Type"),
    ("historyFilterServer", "history.filter.server", "Sunucu", "Server"),
    ("historyFilterAll", "history.filter.all", "Tümü", "All"),
    ("historyCount", "history.count", "%@ kayıt", "%@ entries"),
    ("historyExportJSON", "history.export.json", "JSON olarak dışa aktar…", "Export as JSON…"),
    ("historyExportMarkdown", "history.export.markdown", "Markdown olarak dışa aktar…", "Export as Markdown…"),
    ("historyExportFailed", "history.export.failed", "Dışa aktarılamadı: %@", "Export failed: %@"),
    ("historyKindRefresh", "history.kind.refresh", "Durum değişti", "Status changed"),
    ("historyKindIPChanged", "history.kind.ipChanged", "IP değişti", "IP changed"),
    ("historyKindBanAppeared", "history.kind.banAppeared", "Ban başladı", "Ban detected"),
    ("historyKindBanLifted", "history.kind.banLifted", "Ban kalktı", "Ban lifted"),
    ("historyKindIdentityChanged", "history.kind.identityChanged", "Kimlik değişti", "Identity changed"),
    ("historyKindNameChanged", "history.kind.nameChanged", "Ad değişti", "Name changed"),
    ("historyKindModelChanged", "history.kind.modelChanged", "Model değişti", "Model changed"),
    ("historyKindApply", "history.kind.apply", "Uygulandı", "Applied"),
    ("historyKindFixAttempt", "history.kind.fixAttempt", "Düzeltme denemesi", "Fix attempt"),
    ("historyKindAppUpdateAvailable", "history.kind.appUpdateAvailable", "Güncelleme var", "Update available"),
    ("historyFixRangeBanned", "history.fix.rangeBanned", "IP aralığı banı", "IP range ban"),
    ("historyFixFailed", "history.fix.failed", "Düzeltme başarısız", "Fix failed"),

    # Apply preview (§24)
    ("diffTitle", "diff.title", "Değişiklik önizlemesi", "Change preview"),
    ("diffMessage", "diff.message", "Aşağıdaki satırlar yazılacak. Yaz'a basmadan hiçbir dosya değişmez.", "The lines below will be written. No file changes until you press Write."),
    ("diffWrite", "diff.write", "Yaz", "Write"),

    # Update check (§25)
    ("updateAvailable", "update.available", "Yeni sürüm mevcut: %@", "A new version is available: %@"),
    ("updateIgnore", "update.ignore", "Yoksay", "Ignore"),
    ("updateCheck", "update.check", "Güncellemeleri Denetle…", "Check for Updates…"),

    # Notifications (§23)
    ("settingsNotifications", "settings.notifications", "Bildirimler", "Notifications"),
    ("settingsNotifyBan", "settings.notify.ban", "Ban değişiklikleri (başladı/kalktı)", "Ban changes (started/lifted)"),
    ("settingsNotifyOnline", "settings.notify.online", "Çevrimdışı/çevrimiçi değişiklikleri", "Offline/online changes"),
    ("settingsNotifyMap", "settings.notify.map", "Harita değişiklikleri", "Map changes"),
    ("settingsQuietHours", "settings.quietHours", "Sessiz saatler", "Quiet hours"),
    ("settingsQuietFrom", "settings.quietHours.from", "Başlangıç", "From"),
    ("settingsQuietTo", "settings.quietHours.to", "Bitiş", "To"),
    ("settingsQuietNote", "settings.quietHours.note", "Sessiz saatlerde bildirim gönderilmez; geçmiş kayıtları yine yazılır. Aralık gece yarısını aşabilir (23:00–08:00).", "No notifications are sent during quiet hours; history is still recorded. The range may cross midnight (23:00–08:00)."),
    ("notifyBanAppearedTitle", "notify.banAppeared.title", "Ban başladı", "Ban detected"),
    ("notifyBanLiftedTitle", "notify.banLifted.title", "Ban kalktı", "Ban lifted"),
    ("notifyIPChangedTitle", "notify.ipChanged.title", "Genel IP değişti", "Public IP changed"),
    ("notifyIdentityChangedTitle", "notify.identityChanged.title", "Kimlik değişti", "Identity changed"),
    ("notifyFixAttemptTitle", "notify.fixAttempt.title", "Düzeltme sonucu", "Fix result"),
    ("notifyServerBody", "notify.serverBody", "%@: %@", "%@: %@"),
    ("notifyChangeBody", "notify.changeBody", "%@ → %@", "%@ → %@"),

    # Automatic update and downgrade (§27, §28)
    ("settingsTabGeneral", "settings.tab.general", "Genel", "General"),
    ("settingsTabUpdates", "settings.tab.updates", "Güncellemeler", "Updates"),
    ("updateInstall", "update.install", "Yükle", "Install"),
    ("updateReleaseNotes", "update.releaseNotes", "Sürüm notları", "Release notes"),
    ("updateCurrentVersion", "update.currentVersion", "Mevcut sürüm", "Current version"),
    ("updateLastCheck", "update.lastCheck", "Son kontrol", "Last check"),
    ("updateNever", "update.never", "Henüz denetlenmedi", "Not checked yet"),
    ("updateAutoCheck", "update.autoCheck", "Güncellemeleri otomatik denetle", "Check for updates automatically"),
    ("updateAutoDownload", "update.autoDownload", "Güncellemeleri otomatik indir (kurulum onayla)", "Download updates automatically (install after confirmation)"),
    ("updateCheckNow", "update.checkNow", "Şimdi denetle", "Check Now"),
    ("updateStatusChecking", "update.status.checking", "Denetleniyor…", "Checking…"),
    ("updateStatusUpToDate", "update.status.upToDate", "Uygulama güncel.", "The app is up to date."),
    ("updateStatusDownloading", "update.status.downloading", "İndiriliyor… %@", "Downloading… %@"),
    ("updateStatusVerifying", "update.status.verifying", "Doğrulanıyor…", "Verifying…"),
    ("updateStatusReady", "update.status.ready", "Sürüm %@ indirildi ve doğrulandı; kurulum için Yükle'ye basın.", "Version %@ is downloaded and verified; press Install to install it."),
    ("updateStatusInstalling", "update.status.installing", "Kuruluyor…", "Installing…"),
    ("updateStatusRelaunching", "update.status.relaunching", "Yeniden başlatılıyor…", "Relaunching…"),
    ("updateStatusCancelled", "update.status.cancelled", "İndirme iptal edildi.", "The download was cancelled."),
    ("updateErrorFeed", "update.error.feed", "Sürüm listesi alınamadı.", "Could not load the release list."),
    ("updateErrorInsecure", "update.error.insecure", "Güvenli olmayan indirme adresi reddedildi.", "An insecure download address was rejected."),
    ("updateErrorMissingAsset", "update.error.missingAsset", "Bu sürümün kurulum dosyaları eksik.", "This release has no installable files."),
    ("updateErrorSameVersion", "update.error.sameVersion", "Bu sürüm zaten kurulu.", "This version is already installed."),
    ("updateErrorDownload", "update.error.download", "İndirme başarısız oldu.", "The download failed."),
    ("updateErrorSize", "update.error.size", "İndirilen dosyanın boyutu beklenenden farklı; dosya silindi.", "The downloaded file has an unexpected size; it was deleted."),
    ("updateErrorChecksum", "update.error.checksum", "SHA-256 doğrulaması başarısız; dosya silindi.", "SHA-256 verification failed; the file was deleted."),
    ("updateErrorUnpack", "update.error.unpack", "Paket açılamadı.", "The package could not be unpacked."),
    ("updateErrorSignature", "update.error.signature", "İmza doğrulanamadı; kurulum yapılmadı.", "The signature could not be verified; nothing was installed."),
    ("updateErrorTeam", "update.error.team", "Uygulama beklenen geliştirici (GJ3Y762WQ9) tarafından imzalanmamış; kurulum yapılmadı.", "The app is not signed by the expected developer (GJ3Y762WQ9); nothing was installed."),
    ("updateErrorBundle", "update.error.bundle", "Paket başka bir uygulamaya ait; kurulum yapılmadı.", "The package belongs to a different app; nothing was installed."),
    ("updateErrorVersion", "update.error.version", "Paketteki sürüm seçilen sürümle eşleşmiyor; kurulum yapılmadı.", "The version in the package does not match the selected version; nothing was installed."),
    ("updateErrorNotWritable", "update.error.notWritable", "Uygulama klasörüne yazılamıyor. Uygulamayı Applications klasörüne taşıyın veya yönetici onayı verin.", "Cannot write to the app folder. Move the app to the Applications folder or allow administrator access."),
    ("updateErrorRolledBack", "update.error.rolledBack", "Kurulum başarısız oldu; önceki sürüm geri yüklendi.", "The installation failed; the previous version was restored."),
    ("updateErrorBackupLocation", "update.error.backupLocation", "Kurulum başarısız oldu. Önceki sürüm burada: %@", "The installation failed. The previous version is here: %@"),
    ("updateErrorDataBackup", "update.error.dataBackup", "Veri yedeği oluşturulamadı; sürüm değiştirilmedi: %@", "Could not back up the data; the version was not changed: %@"),
    ("updateHistory", "update.history", "Sürüm geçmişi", "Version history"),
    ("updateHistoryEmpty", "update.history.empty", "Sürüm listesi henüz alınmadı. Şimdi denetle'ye basın.", "The release list has not been loaded yet. Press Check Now."),
    ("updateCurrentBadge", "update.currentBadge", "Mevcut", "Current"),
    ("updateDowngrade", "update.downgrade", "Bu sürüme dön", "Revert to This Version"),
    ("updateConfirmInstallTitle", "update.confirm.installTitle", "Sürüm %@ yüklensin mi?", "Install version %@?"),
    ("updateConfirmDowngradeTitle", "update.confirm.downgradeTitle", "%@ sürümüne dönülsün mü?", "Revert to version %@?"),
    ("updateConfirmSize", "update.confirm.size", "İndirme boyutu: %@", "Download size: %@"),
    ("updateConfirmDowngradeWarning", "update.confirm.downgradeWarning", "Eski sürüm, yeni sürümün yazdığı verileri okuyamayabilir. Gerekirse yedekten geri yükleyebilirsiniz.", "An older version may not be able to read data written by the newer one. You can restore from a backup if needed."),
    ("updateConfirmBackupData", "update.confirm.backupData", "Önce veriyi yedekle", "Back up data first"),
    ("updateConfirmRelaunch", "update.confirm.relaunch", "İmza ve sürüm doğrulandıktan sonra uygulama değiştirilir ve yeniden başlatılır.", "After the signature and version are verified, the app is replaced and relaunched."),
    ("updateConfirmBlockedData", "update.confirm.blockedData", "Bir veri işlemi (geri yükleme, silme veya içe aktarma) sürerken yüklenemez; bittiğinde yeniden deneyin.", "Can't install while a data operation (restore, erase or import) is running; try again when it is done."),
    ("updateConfirmBlockedBusy", "update.confirm.blockedBusy", "Başka bir güncelleme işlemi sürüyor; bittiğinde yeniden deneyin.", "Another update task is running; try again when it is done."),
    ("updateNotesEmpty", "update.notesEmpty", "Sürüm notu yok.", "No release notes."),
    ("updateBackupsCount", "update.backups.count", "Veri yedekleri: %@", "Data backups: %@"),
    ("updateBackupsClear", "update.backups.clear", "Yedekleri temizle", "Remove Backups"),
    ("updateBackupsClearConfirm", "update.backups.clearConfirm", "Tüm veri yedekleri silinsin mi?", "Delete all data backups?"),
    ("restoreBanner", "restore.banner", "Kayıt bu sürümle okunamıyor. %@ tarihli veri yedeğini geri yükleyebilirsiniz.", "This version cannot read the record. You can restore the data backup from %@."),
    ("restoreAction", "restore.action", "Yedekten geri yükle", "Restore from Backup"),
    ("restoreConfirmTitle", "restore.confirmTitle", "Yedekten geri yüklensin mi?", "Restore from backup?"),
    ("restoreConfirmMessage", "restore.confirmMessage", "Mevcut veriler önce ayrı bir yedeğe alınır, ardından %@ tarihli yedek geri yüklenir ve uygulama yeniden başlatılır.", "The current data is backed up first; then the backup from %@ is restored and the app relaunches."),
    ("restoreFailed", "restore.failed", "Yedek geri yüklenemedi: %@", "The backup could not be restored: %@"),

    # v2.0: join the game (§29)
    ("gameJoin", "game.join", "Oyuna gir", "Join Game"),
    ("gameJoinConfirmTitle", "game.join.confirmTitle", "Oyun açık; yeni bağlantı mevcut oyunu kapatır", "The game is open; a new connection closes the current game"),
    ("gameJoinConfirmMessage", "game.join.confirmMessage", "%@ sunucusuna bağlanılsın mı?", "Connect to %@?"),
    ("gameJoinConfirmAction", "game.join.confirmAction", "Bağlan", "Connect"),
    ("gameErrorTitle", "game.error.title", "Oyuna girilemedi", "Could not join the game"),
    ("gameErrorAppNotFound", "game.error.appNotFound", "Xash3D bulunamadı. /Applications/Xash3D-FWGS.app gerekli.", "Xash3D was not found. /Applications/Xash3D-FWGS.app is required."),
    ("gameErrorInvalidHost", "game.error.invalidHost", "Sunucu adresi geçersiz; bağlanılacak IP yok.", "The server address is invalid; there is no IP to connect to."),
    ("gameErrorResolution", "game.error.resolution", "Sunucu adı IP adresine çözümlenemedi.", "The server name could not be resolved to an IP address."),
    ("gameErrorGamedir", "game.error.gamedir", "Profildeki oyun klasörü adı geçersiz.", "The game folder name in the profile is invalid."),
    ("gameErrorLaunch", "game.error.launch", "Oyun başlatılamadı (kod %@).", "The game could not be started (code %@)."),

    # v2.0: groups and favorites (§31)
    ("serversOther", "servers.other", "Diğer", "Other"),
    ("serversFilterBanned", "servers.filter.banned", "Yalnız banlıları göster", "Show banned only"),
    ("serversFilterFavorites", "servers.filter.favorites", "Yalnız favoriler", "Favorites only"),
    ("serversFilterEmpty", "servers.filter.empty", "Filtreye uyan sunucu yok.", "No server matches the filter."),
    ("serverFavorite", "server.favorite", "Favori", "Favorite"),
    ("serverFavoriteAdd", "server.favorite.add", "Favorilere ekle", "Add to Favorites"),
    ("serverFavoriteRemove", "server.favorite.remove", "Favorilerden çıkar", "Remove from Favorites"),
    ("serverMoveUp", "server.moveUp", "Yukarı taşı", "Move Up"),
    ("serverMoveDown", "server.moveDown", "Aşağı taşı", "Move Down"),
    ("serverFormGroup", "server.form.group", "Grup", "Group"),
    ("serverFormGroupNone", "server.form.groupNone", "Grup yok", "No group"),
    ("serverFormGroupNew", "server.form.groupNew", "Yeni grup…", "New group…"),
    ("serverFormGroupName", "server.form.groupName", "Yeni grup adı", "New group name"),

    # v2.0: notes and appeal tracking (§32)
    ("serverDetails", "server.details", "Notlar ve itiraz…", "Notes and Appeal…"),
    ("serverDetailsTitle", "server.details.title", "%@ · Sunucu ayrıntıları", "%@ · Server details"),
    ("notesTitle", "notes.title", "Notlar", "Notes"),
    ("notesCount", "notes.count", "%@ / 2000", "%@ / 2000"),
    ("notesTooLong", "notes.tooLong", "Not en fazla 2000 karakter olabilir.", "A note can have at most 2000 characters."),
    ("notesHasNote", "notes.hasNote", "Not var", "Has a note"),
    ("appealTitle", "appeal.title", "İtiraz", "Appeal"),
    ("appealNone", "appeal.none", "İtiraz kaydı yok.", "No appeal recorded."),
    ("appealAdd", "appeal.add", "İtiraz kaydı ekle", "Add Appeal"),
    ("appealEdit", "appeal.edit", "İtirazı düzenle", "Edit Appeal"),
    ("appealRemove", "appeal.remove", "İtiraz kaydını sil", "Delete Appeal"),
    ("appealSentAt", "appeal.sentAt", "Gönderim tarihi", "Sent on"),
    ("appealChannel", "appeal.channel", "Kanal", "Channel"),
    ("appealChannelDiscord", "appeal.channel.discord", "Discord", "Discord"),
    ("appealChannelTelegram", "appeal.channel.telegram", "Telegram", "Telegram"),
    ("appealChannelForum", "appeal.channel.forum", "Forum", "Forum"),
    ("appealChannelEmail", "appeal.channel.email", "E-posta", "Email"),
    ("appealChannelOther", "appeal.channel.other", "Diğer", "Other"),
    ("appealStatus", "appeal.status", "Durum", "Status"),
    ("appealStatusSent", "appeal.status.sent", "Gönderildi", "Sent"),
    ("appealStatusAnswered", "appeal.status.answered", "Yanıtlandı", "Answered"),
    ("appealStatusRejected", "appeal.status.rejected", "Reddedildi", "Rejected"),
    ("appealStatusAccepted", "appeal.status.accepted", "Kabul edildi", "Accepted"),
    ("appealFollowUp", "appeal.followUp", "Takip tarihi", "Follow-up date"),
    ("appealFollowUpSet", "appeal.followUp.set", "Takip tarihi belirle", "Set a follow-up date"),
    ("appealFollowUpDue", "appeal.followUp.due", "Takip zamanı geldi: %@", "Follow-up due: %@"),
    ("appealSummary", "appeal.summary", "Özet", "Summary"),
    ("appealProblemChannel", "appeal.problem.channel", "Kanal seçin.", "Choose a channel."),
    ("appealProblemSummary", "appeal.problem.summary", "Özet en fazla 2000 karakter olabilir.", "A summary can have at most 2000 characters."),
    ("appealProblemFollowUp", "appeal.problem.followUp", "Takip tarihi gönderim tarihinden önce olamaz.", "The follow-up date cannot be before the sent date."),
    ("appealProblemTransition", "appeal.problem.transition", "Bu durum değişikliğine izin verilmiyor: %@ → %@", "This status change is not allowed: %@ → %@"),
    ("historyKindAppeal", "history.kind.appeal", "İtiraz", "Appeal"),

    # v2.0: share card (§33)
    ("shareCardCreate", "shareCard.create", "Paylaşım kartı oluştur", "Create Share Card"),
    ("shareCardServer", "shareCard.server", "Sunucu", "Server"),
    ("shareCardCID", "shareCard.cid", "CID", "CID"),
    ("shareCardPlayer", "shareCard.player", "Oyuncu", "Player"),
    ("shareCardDate", "shareCard.date", "Tarih", "Date"),
    ("shareCardCopy", "shareCard.copy", "Panoya kopyala", "Copy to Clipboard"),
    ("shareCardSave", "shareCard.save", "Diske kaydet", "Save to Disk"),
    ("shareCardSaved", "shareCard.saved", "Kaydedildi: %@", "Saved: %@"),
    ("shareCardSaveFailed", "shareCard.saveFailed", "Kart kaydedilemedi: %@", "The card could not be saved: %@"),
    ("shareCardFailed", "shareCard.failed", "Kart oluşturulamadı.", "The card could not be created."),

    # v2.0: menu bar and launch at login (§30)
    ("menuBarShow", "menuBar.show", "Göster", "Show"),
    ("menuBarSettings", "menuBar.settings", "Ayarlar…", "Settings…"),
    ("menuBarQuit", "menuBar.quit", "Çık", "Quit"),
    # §60 quick CID
    ("menuBarStatusLine", "menuBar.statusLine", "%@ · %@", "%@ · %@"),
    ("menuBarCopyCID", "menuBar.copyCID", "CID'yi kopyala", "Copy CID"),
    ("menuBarCopyCIDOf", "menuBar.copyCIDOf", "CID'yi kopyala (%@)", "Copy CID (%@)"),
    ("menuBarCopyRawID", "menuBar.copyRawID", "Ham kimliği kopyala", "Copy Raw Identity"),
    ("menuBarCopyFailed", "menuBar.copyFailed", "Panoya kopyalanamadı", "Could not copy to the clipboard"),
    ("menuBarServers", "menuBar.servers", "Sunucular", "Servers"),
    ("settingsMenuBar", "settings.menuBar", "Menü çubuğunda göster", "Show in menu bar"),
    ("settingsMenuBarHint", "settings.menuBar.hint", "Açıkken pencere kapansa da uygulama çalışır ve durum 30 dakikada bir yenilenir.", "While on, the app keeps running when the window is closed and the status is refreshed every 30 minutes."),
    ("settingsLaunchAtLogin", "settings.launchAtLogin", "Açılışta başlat", "Launch at login"),
    ("settingsLaunchAtLoginApproval", "settings.launchAtLogin.approval", "Sistem Ayarları > Genel > Giriş Öğeleri'nde onay bekliyor.", "Waiting for approval in System Settings > General > Login Items."),
    ("settingsLaunchAtLoginOnFailed", "settings.launchAtLogin.onFailed", "Açılışta başlat açılamadı: %@", "Could not turn on launch at login: %@"),
    ("settingsLaunchAtLoginOffFailed", "settings.launchAtLogin.offFailed", "Açılışta başlat kapatılamadı: %@", "Could not turn off launch at login: %@"),
    # v2.1: language selector (§35)
    ("settingsLanguage", "settings.language", "Dil / Language", "Dil / Language"),
    ("languageSystem", "language.system", "Sistem", "System"),
    ("languageSystemResolved", "language.systemResolved", "Sistem (%@)", "System (%@)"),
    ("languageTurkish", "language.tr", "Türkçe", "Türkçe"),
    ("languageEnglish", "language.en", "English", "English"),
    ("settingsLanguageNote", "settings.language.note", "Uygulama adı (Dock ve menü çubuğu) sistem diline bağlıdır; buradan değişmez.", "The app name (Dock and menu bar) follows the system language and does not change here."),

    # v2.2: appeal tracking (§36)
    ("appealTimeline", "appeal.timeline", "Zaman çizelgesi", "Timeline"),
    ("appealPostpone", "appeal.postpone", "Takip tarihini ertele", "Postpone follow-up"),
    ("appealPostponeOneDay", "appeal.postpone.oneDay", "+1 gün", "+1 day"),
    ("appealPostponeThreeDays", "appeal.postpone.threeDays", "+3 gün", "+3 days"),
    ("appealReminderTitle", "appeal.reminder.title", "İtiraz takibi: %@", "Appeal follow-up: %@"),
    ("appealReminderBody", "appeal.reminder.body", "Takip tarihi geldi (%@). İtiraz durumu: %@.", "The follow-up date has come (%@). Appeal status: %@."),
    ("historyKindNote", "history.kind.note", "Not değişti", "Note changed"),

    # v2.2: interfaces and VPN (§37)
    ("networkInterfaces", "network.interfaces", "Arayüzler", "Interfaces"),
    ("networkInterfacesEmpty", "network.interfaces.empty", "Arayüz bulunamadı.", "No interfaces found."),
    ("networkInterfaceActive", "network.interface.active", "Aktif", "Active"),
    ("networkInterfaceInactive", "network.interface.inactive", "Pasif", "Inactive"),
    ("networkInterfaceVPN", "network.interface.vpn", "VPN", "VPN"),
    ("networkInterfaceEgress", "network.interface.egress", "Çıkış arayüzü", "Egress interface"),
    ("networkEgress", "network.egress", "Çıkış", "Egress"),
    ("networkVPN", "network.vpn", "VPN durumu", "VPN status"),
    ("networkVPNActive", "network.vpn.active", "VPN aktif", "VPN active"),
    ("networkVPNNone", "network.vpn.none", "VPN yok", "No VPN"),
    ("networkVPNWarning", "network.vpn.warning", "VPN aktif — ban sonucu VPN çıkışına aittir.", "VPN active — the ban result belongs to the VPN exit."),

    # v2.2: ban matrix (§38)
    ("banMatrixTitle", "banMatrix.title", "Ban matrisi", "Ban Matrix"),
    ("banMatrixOpen", "banMatrix.open", "Ban matrisi…", "Ban Matrix…"),
    ("banMatrixServer", "banMatrix.server", "Sunucu", "Server"),
    ("banMatrixAddress", "banMatrix.address", "Adres", "Address"),
    ("banMatrixIPBan", "banMatrix.ipBan", "IP banı", "IP ban"),
    ("banMatrixCIDBan", "banMatrix.cidBan", "CID banı", "CID ban"),
    ("banMatrixRange", "banMatrix.range", "Aralık", "Range"),
    ("banMatrixLastCheck", "banMatrix.lastCheck", "Son kontrol", "Last check"),
    ("banMatrixCellBanned", "banMatrix.cell.banned", "Ban var", "Banned"),
    ("banMatrixCellClear", "banMatrix.cell.clear", "Yok", "Clear"),
    ("banMatrixCellUnknown", "banMatrix.cell.unknown", "Belirsiz", "Unknown"),
    ("banMatrixCellNotApplicable", "banMatrix.cell.notApplicable", "Uygulanamaz", "Not applicable"),
    ("banMatrixCount", "banMatrix.count", "%@ sunucu · %@ banlı", "%@ servers · %@ banned"),
    ("banMatrixEmpty", "banMatrix.empty", "Henüz sunucu yok.", "No servers yet."),
    ("banMatrixExportCSV", "banMatrix.exportCSV", "CSV dışa aktar…", "Export CSV…"),
    ("exportSaved", "export.saved", "Dışa aktarıldı: %@", "Exported: %@"),
    ("exportFailed", "export.failed", "Dışa aktarılamadı: %@", "Could not export: %@"),

    # v2.2: ping/uptime charts (§39)
    ("metricsTitle", "metrics.title", "Ping ve uptime (son 24 saat)", "Ping and uptime (last 24 hours)"),
    ("metricsUptime", "metrics.uptime", "Son 24 saat uptime: %@", "Uptime, last 24 hours: %@"),
    ("metricsNoData", "metrics.noData", "Son 24 saatte veri yok.", "No data in the last 24 hours."),
    ("metricsPing", "metrics.ping", "Ping (ms)", "Ping (ms)"),
    ("metricsPlayers", "metrics.players", "Oyuncular", "Players"),
    ("metricsTime", "metrics.time", "Saat", "Time"),

    # v2.2: ban list URL (§40)
    ("banListTitle", "banList.title", "Ban listesi", "Ban list"),
    ("banListField", "banList.field", "URL şablonu", "URL template"),
    ("banListSearch", "banList.search", "Ban listesinde ara", "Search Ban List"),
    ("banListErrorEmpty", "banList.error.empty", "URL şablonu girin.", "Enter a URL template."),
    ("banListErrorHTTPS", "banList.error.https", "Adres https:// ile başlamalı.", "The address must start with https://."),
    ("banListErrorPlaceholder", "banList.error.placeholder", "En az bir yer tutucu gerekli: {cid}, {ip}, {host} veya {port}.", "At least one placeholder is required: {cid}, {ip}, {host} or {port}."),
    ("banListErrorUnknown", "banList.error.unknown", "Bilinmeyen yer tutucu: {%@}", "Unknown placeholder: {%@}"),
    ("banListErrorInvalid", "banList.error.invalid", "Geçerli bir URL değil.", "Not a valid URL."),
    ("banListErrorMissing", "banList.error.missing", "Bu sunucu için {%@} değeri henüz yok; önce Yenile'ye basın.", "There is no {%@} value for this server yet; press Refresh first."),
    ("banListErrorTooLong", "banList.error.tooLong", "URL şablonu en fazla %@ karakter olabilir.", "The URL template can be at most %@ characters."),
    ("banListErrorWhitespace", "banList.error.whitespace", "URL şablonunda boşluk olamaz.", "The URL template can't contain spaces."),
    # §59 template library
    ("banListPreset", "banList.preset", "Şablon", "Template"),
    ("banListPresetCustom", "banList.preset.custom", "Özel", "Custom"),
    ("banListPresetHint", "banList.preset.hint", "Şablonu seçtikten sonra örnek alan adını kendi panelinizin adresiyle değiştirin.", "After picking a template, replace the example domain with your own panel's address."),
    ("banListPresetPlaceholders", "banList.preset.placeholders", "Yer tutucular: %@", "Placeholders: %@"),
    ("banListPresetSourceBans", "banList.preset.sourcebans", "SourceBans++", "SourceBans++"),
    ("banListPresetSourceBansInfo", "banList.preset.sourcebans.info", "SourceBans++ ban listesinde CID ile arar.", "Searches the SourceBans++ ban list by CID."),
    ("banListPresetAMXBans", "banList.preset.amxbans", "AMXBans", "AMXBans"),
    ("banListPresetAMXBansInfo", "banList.preset.amxbans.info", "AMXBans ban aramasında kimlik alanına CID yazar.", "Puts the CID into the identity field of the AMXBans ban search."),
    ("banListPresetHLstatsX", "banList.preset.hlstatsx", "HLstatsX", "HLstatsX"),
    ("banListPresetHLstatsXInfo", "banList.preset.hlstatsx.info", "HLstatsX oyuncu aramasında benzersiz kimliğe (CID) göre arar.", "Searches HLstatsX players by unique ID (CID)."),
    ("banListPresetGenericCID", "banList.preset.genericCID", "Genel (CID)", "Generic (CID)"),
    ("banListPresetGenericCIDInfo", "banList.preset.genericCID.info", "CID ve sunucu adresini sorgu olarak gönderen genel panel.", "Generic panel that receives the CID and the server address as a query."),
    ("banListPresetGenericIP", "banList.preset.genericIP", "Genel (IP)", "Generic (IP)"),
    ("banListPresetGenericIPInfo", "banList.preset.genericIP.info", "IP ve sunucu adresini sorgu olarak gönderen genel panel.", "Generic panel that receives the IP and the server address as a query."),
    ("banListApplyAll", "banList.applyAll", "Tüm sunuculara uygula", "Apply to All Servers"),
    ("banListAppliedAll", "banList.appliedAll", "Şablon %@ sunucuya uygulandı; kalıcı olması için kaydedin.", "Template applied to %@ servers; save to keep it."),

    # v2.2: diagnostics package (§41)
    ("diagnosticsCreate", "diagnostics.create", "Teşhis paketi oluştur…", "Create Diagnostics Package…"),
    ("diagnosticsNote", "diagnostics.note", "ZIP; sürüm ve sistem bilgisi, maskelenmiş kayıt (IP adresleri ve ev klasörü gizlenir), son geçmiş ve metrik satırları ile güncelleme durumunu içerir. Oyun dosyaları eklenmez.", "ZIP with version and system info, the masked record (IP addresses and the home folder are hidden), recent history and metrics lines and the update state. No game files are included."),
    ("diagnosticsSaved", "diagnostics.saved", "Teşhis paketi kaydedildi: %@", "Diagnostics package saved: %@"),
    ("diagnosticsFailed", "diagnostics.failed", "Teşhis paketi kaydedilemedi: %@", "Could not save the diagnostics package: %@"),

    # v2.6: settings export / import (§46)
    ("dataSectionTitle", "data.section.title", "Veri", "Data"),
    ("dataExport", "data.export", "Dışa Aktar…", "Export…"),
    ("dataImport", "data.import", "İçe Aktar…", "Import…"),
    ("dataNote", "data.note", "Ayarları (isteğe bağlı sunucularla birlikte) bir JSON dosyasına aktarın veya dosyadan alın. Ban/metrik geçmişi, CID değerleri ve kimlik dosyaya yazılmaz.", "Export the settings (optionally with the servers) to a JSON file or load them from a file. Ban/metric history, CID values and the identity are never written to the file."),
    ("exportTitle", "export.title", "Ayarları Dışa Aktar", "Export Settings"),
    ("exportScope", "export.scope", "Kapsam", "Scope"),
    ("exportScopeSettings", "export.scope.settings", "Yalnızca ayarlar", "Settings only"),
    ("exportScopeServers", "export.scope.servers", "Ayarlar + sunucular", "Settings + servers"),
    ("exportIncludeDataRoot", "export.includeDataRoot", "Veri kökünü de aktar", "Also export the data root"),
    ("exportDataRootNote", "export.dataRootNote", "Varsayılan olarak veri kökü dosyaya yazılmaz; başka bir Mac'e taşırken yol değişebilir.", "The data root is not written by default; the path may differ when moving to another Mac."),
    ("exportAction", "export.action", "Dışa Aktar", "Export"),
    ("importTitle", "import.title", "Ayarları İçe Aktar", "Import Settings"),
    ("importFile", "import.file", "Dosya: %@", "File: %@"),
    ("importPreview", "import.preview", "Önizleme", "Preview"),
    ("importSettingsCount", "import.settingsCount", "Ayar sayısı: %@", "Settings: %@"),
    ("importServersCount", "import.serversCount", "Sunucu sayısı: %@", "Servers: %@"),
    ("importNoServers", "import.noServers", "Dosyada sunucu yok; sunucu listesi değişmez.", "The file has no servers; the server list stays unchanged."),
    ("importConflicts", "import.conflicts", "Çakışan sunucu (aynı host:port): %@", "Conflicting servers (same host:port): %@"),
    ("importInvalid", "import.invalid", "Geçersiz satır/değer: %@", "Invalid rows/values: %@"),
    ("importMode", "import.mode", "Mod", "Mode"),
    ("importModeMerge", "import.mode.merge", "Birleştir", "Merge"),
    ("importModeReplace", "import.mode.replace", "Değiştir", "Replace"),
    ("importModeMergeNote", "import.mode.mergeNote", "Ayarlar uygulanır; sunucular host:port ile eşleşir ve güncellenir, yeniler eklenir, yalnız yerelde olanlar korunur.", "Settings are applied; servers are matched by host:port and updated, new ones are added, local-only ones are kept."),
    ("importModeReplaceNote", "import.mode.replaceNote", "Mevcut sunucu listesi dosyadakiyle değiştirilir. Önce kayıt dosyasının yedeği alınır (profile.json.appbak-…). Geri alma yok.", "The server list is replaced by the one in the file. The record is backed up first (profile.json.appbak-…). There is no undo."),
    ("importIncludeDataRoot", "import.includeDataRoot", "Veri kökünü de uygula", "Also apply the data root"),
    ("importAction", "import.action", "İçe Aktar", "Import"),
    ("importDone", "import.done", "İçe aktarıldı.", "Import finished."),
    ("importSummary", "import.summary", "Eklenen: %@ · Güncellenen: %@ · Atlanan: %@", "Added: %@ · Updated: %@ · Skipped: %@"),
    ("importSettingsApplied", "import.settingsApplied", "Uygulanan ayar: %@", "Settings applied: %@"),
    ("importSettingsSkipped", "import.settingsSkipped", "Atlanan ayar: %@", "Settings skipped: %@"),
    ("importSettingsInvalid", "import.settingsInvalid", "Geçersiz ayar (uygulanmadı): %@", "Invalid settings (not applied): %@"),
    ("importDataRootChanged", "import.dataRootChanged", "Veri kökü değişti: %@", "Data root changed: %@"),
    ("importDataRootRejected", "import.dataRootRejected", "Veri kökü uygulanmadı (klasör yok veya geçersiz): %@", "Data root not applied (missing or invalid folder): %@"),
    ("importDataRootInvalidPreview", "import.dataRootInvalidPreview", "Veri kökü var olan bir klasör değil; uygulanmayacak", "Data root is not an existing folder; it will not be applied"),
    ("importLaunchAtLoginOn", "import.launchAtLogin.on", "Açılışta başlat açıldı", "Launch at login turned on"),
    ("importLaunchAtLoginOff", "import.launchAtLogin.off", "Açılışta başlat kapatıldı", "Launch at login turned off"),
    ("importErrorBusy", "import.error.busy", "Bir veri işlemi (geri yükleme, silme veya güncelleme) sürerken içe aktarılamaz; bittiğinde yeniden deneyin.", "Can't import while a data operation (restore, erase or update) is running; try again when it is done."),
    ("importBackupFile", "import.backupFile", "Yedek: %@", "Backup: %@"),
    ("importUnsavedNote", "import.unsavedNote", "Değişiklikler henüz kaydedilmedi; kalıcı olması için Kaydet'e basın.", "The changes are not saved yet; press Save to keep them."),
    ("importErrorUnreadable", "import.error.unreadable", "Dosya okunamadı.", "The file could not be read."),
    ("importErrorTooLarge", "import.error.tooLarge", "Dosya çok büyük.", "The file is too large."),
    ("importErrorSymlink", "import.error.symlink", "Sembolik bağlantılar kabul edilmez.", "Symbolic links are not accepted."),
    ("importErrorNotJSON", "import.error.notJSON", "Dosya geçerli bir JSON değil.", "The file is not valid JSON."),
    ("importErrorMissingVersion", "import.error.missingVersion", "Dosyada şema sürümü yok.", "The file has no schema version."),
    ("importErrorUnsupportedVersion", "import.error.unsupportedVersion", "Desteklenmeyen şema sürümü: %@", "Unsupported schema version: %@"),
    ("importErrorInvalid", "import.error.invalid", "Dosya beklenen biçimde değil (eksik alan veya yanlış tür).", "The file is not in the expected format (missing field or wrong type)."),
    ("importErrorBackup", "import.error.backup", "Yedek alınamadı, içe aktarma yapılmadı: %@", "Could not back up the record, nothing was imported: %@"),

    # v2.2: App Intents / Shortcuts (§41); keys are referenced by LocalizedStringResource in the intents
    ("intentCheckBanTitle", "intent.checkBan.title", "Sunucu banını kontrol et", "Check Server Ban"),
    ("intentShowCIDTitle", "intent.showCID.title", "CID'imi göster", "Show My CID"),
    ("intentRefreshTitle", "intent.refresh.title", "Yenile", "Refresh"),
    ("intentCheckBanShort", "intent.short.checkBan", "Ban kontrolü", "Ban Check"),
    ("intentShowCIDShort", "intent.short.showCID", "CID'im", "My CID"),
    ("intentRefreshShort", "intent.short.refresh", "Durumu yenile", "Refresh Status"),
    ("intentServerType", "intent.server.type", "Sunucu", "Server"),
    ("intentParameterServer", "intent.parameter.server", "Sunucu", "Server"),
    ("intentDialogBan", "intent.dialog.ban", "%@: %@", "%@: %@"),
    ("intentDialogCID", "intent.dialog.cid", "%@ için CID: %@", "CID for %@: %@"),
    ("intentDialogRefresh", "intent.dialog.refresh", "Durum: %@", "Status: %@"),
    ("intentErrorNoRecord", "intent.error.noRecord", "Kayıt yok. Uygulamada Yenile ve Kaydet'e basın.", "No record. Press Refresh and Save in the app."),
    ("intentErrorNoServers", "intent.error.noServers", "Kayıtta sunucu yok.", "The record has no servers."),
    ("intentErrorServerNotFound", "intent.error.serverNotFound", "Sunucu bulunamadı.", "Server not found."),
    ("intentErrorAmbiguous", "intent.error.ambiguous", "Birden fazla sunucu eşleşti; sunucuyu seçin.", "More than one server matches; choose the server."),
    ("intentErrorIdentityMissing", "intent.error.identityMissing", "Kimlik dosyası bulunamadı; CID hesaplanamıyor.", "No identity file was found; the CID cannot be computed."),
    ("intentErrorResolution", "intent.error.resolution", "Sunucu adresi çözümlenemedi.", "The server address could not be resolved."),

    # v2.3: watched servers (§42)
    ("watchToggleOn", "watch.toggle.on", "Bu sunucuyu izle", "Watch This Server"),
    ("watchToggleOff", "watch.toggle.off", "İzlemeyi bırak", "Stop Watching"),
    ("watchBadge", "watch.badge", "İzleniyor", "Watching"),
    ("watchSectionTitle", "watch.section.title", "İzleme", "Watching"),
    ("watchDescription", "watch.description", "Ban başlayınca veya kalkınca, sunucu erişilemez olunca, 10 dakikadan uzun kesintiden sonra yeniden açılınca ve harita değişince bildirim gönderilir. İlk kontrol yalnız başlangıç durumunu kaydeder.", "You are notified when a ban appears or is lifted, when the server becomes unreachable, when it is back after an outage of more than 10 minutes and when the map changes. The first check only records the starting state."),
    ("watchBackgroundNote", "watch.backgroundNote", "Menü çubuğu modu kapalıyken arka planda kontrol yapılmaz; değişiklikler yalnız yenilemede fark edilir.", "While the menu bar mode is off there are no background checks; changes are noticed only when refreshing."),
    ("serversFilterWatched", "servers.filter.watched", "Yalnız izlenenler", "Watched only"),
    ("historyKindWatchBanAppeared", "history.kind.watchBanAppeared", "İzleme: ban başladı", "Watch: ban detected"),
    ("historyKindWatchBanLifted", "history.kind.watchBanLifted", "İzleme: ban kalktı", "Watch: ban lifted"),
    ("historyKindWatchOffline", "history.kind.watchOffline", "İzleme: erişilemez", "Watch: unreachable"),
    ("historyKindWatchOnline", "history.kind.watchOnline", "İzleme: yeniden çevrimiçi", "Watch: back online"),
    ("historyKindWatchMapChanged", "history.kind.watchMapChanged", "İzleme: harita değişti", "Watch: map changed"),
    ("historyWatchOnlineAfter", "history.watch.onlineAfter", "%@ dakika kesintiden sonra", "after an outage of %@ minutes"),
    ("watchNotifyBanTitle", "watch.notify.ban.title", "İzlenen sunucuda ban: %@", "Ban on a watched server: %@"),
    ("watchNotifyBanBody", "watch.notify.ban.body", "Tür: %@. Ayrıntılar için uygulamayı açın.", "Type: %@. Open the app for details."),
    ("watchNotifyLiftedTitle", "watch.notify.lifted.title", "Ban kalktı: %@", "Ban lifted: %@"),
    ("watchNotifyLiftedBody", "watch.notify.lifted.body", "Sunucu artık sizi engellemiyor.", "The server no longer blocks you."),
    ("watchNotifyOfflineTitle", "watch.notify.offline.title", "Sunucu erişilemez: %@", "Server unreachable: %@"),
    ("watchNotifyOfflineBody", "watch.notify.offline.body", "Son kontrolde yanıt vermedi.", "It did not answer the last check."),
    ("watchNotifyOnlineTitle", "watch.notify.online.title", "Sunucu yeniden çevrimiçi: %@", "Server back online: %@"),
    ("watchNotifyOnlineBody", "watch.notify.online.body", "%@ dakikalık kesintiden sonra yeniden yanıt veriyor.", "It answers again after an outage of %@ minutes."),
    ("watchNotifyMapTitle", "watch.notify.map.title", "Harita değişti: %@", "Map changed: %@"),
    ("watchNotifyMapBody", "watch.notify.map.body", "%@ → %@", "%@ → %@"),
    # §43 userconfig.cfg override + model catalog
    ("configOverrideWarning", "config.override.warning", "userconfig.cfg içindeki name/model satırı config.cfg'yi eziyor. Oyun içi değişiklikler kalıcı olmaz.", "The name/model line in userconfig.cfg overrides config.cfg. In-game changes will not persist."),
    ("configOverrideRemove", "config.override.remove", "Satırı kaldır", "Remove Line"),
    ("configOverrideConfirmTitle", "config.override.confirm.title", "userconfig.cfg satırı kaldırılsın mı?", "Remove the userconfig.cfg line?"),
    ("configOverrideConfirmMessage", "config.override.confirm.message", "Önce userconfig.cfg yedeklenir; yalnız %@ satırı // ile yoruma alınır. Etkin değer config.cfg'den okunur.", "userconfig.cfg is backed up first; only the %@ line is commented out with //. The effective value is then read from config.cfg."),
    ("configOverrideDone", "config.override.done", "Satır kaldırıldı · yedek: %@", "Line removed · backup: %@"),
    ("editOverrideMissing", "edit.overrideMissing", "userconfig.cfg içinde kaldırılacak satır bulunamadı.", "No line to remove was found in userconfig.cfg."),
    ("historyKindConfigOverrideRemoved", "history.kind.configOverrideRemoved", "Override satırı kaldırıldı", "Override line removed"),
    ("modelSourceLocal", "model.source.local", "Yerel", "Local"),
    ("modelSourceDownloaded", "model.source.downloaded", "İndirilen", "Downloaded"),
    ("modelSourceTooltip", "model.source.tooltip", "Kaynak: %@", "Source: %@"),
    ("profileModelServerNote", "profile.model.serverNote", "Bazı sunucular modeli kendi tarafında zorlar; bu durumda seçim o sunucuda görünmez.", "Some servers force the model on their side; in that case your choice is not visible on that server."),

    # v2.6 main window redesign (Claude Design handoff)
    ("toolbarCheckingServers", "toolbar.checkingServers", "%@ sunucu kontrol ediliyor…", "Checking %@ servers…"),
    ("toolbarMoreReasons", "toolbar.moreReasons", "%@ · +%@ daha", "%@ · +%@ more"),
    ("profileEdited", "profile.edited", "Değişti", "Edited"),
    ("profilePending", "profile.pending", "Uygulanmamış değişiklik: %@", "Changes not applied: %@"),
    ("profileShowInFinder", "profile.showInFinder", "Finder'da göster", "Show in Finder"),
    ("profileEmptyTitle", "profile.empty.title", "Kimlik bulunamadı", "No identity found"),
    ("profileErrorTitle", "profile.error.title", "Kimlik okunamadı", "Couldn't read identity"),
    ("profileScanAgain", "profile.scanAgain", "Yeniden tara", "Scan Again"),
    ("profileNameRecent", "profile.name.recent", "Son kullanılan adlar", "Recent names"),
    ("networkCopyIP", "network.copyIP", "Genel IP'yi kopyala", "Copy public IP"),
    ("networkEmptyTitle", "network.empty.title", "Bağlı değil", "Not connected"),
    ("networkEmptyBody", "network.empty.body", "Etkin ağ arayüzü yok. Ban kontrolleri için bir ağa bağlanın.", "No active network interface. Connect to a network to run ban checks."),
    ("networkKindPhysical", "network.kind.physical", "Fiziksel", "Physical"),
    ("networkKindTunnel", "network.kind.tunnel", "Tünel", "Tunnel"),
    ("networkKindBridge", "network.kind.bridge", "Köprü", "Bridge"),
    ("serversSearch", "servers.search", "Sunucularda ara", "Filter servers"),
    ("serversFilterOptions", "servers.filterOptions", "Filtre seçenekleri", "Filter options"),
    ("serversChipBanned", "servers.chip.banned", "Banlı", "Banned"),
    ("serversChipFavorites", "servers.chip.favorites", "Favoriler", "Favorites"),
    ("serversChipWatched", "servers.chip.watched", "İzlenen", "Watched"),
    ("serversShowOnly", "servers.showOnly", "Yalnızca göster", "Show only"),
    ("serversGroupBy", "servers.groupBy", "Grupla", "Group by"),
    ("serversGroupNone", "servers.groupNone", "Gruplama yok", "No grouping"),
    ("serversHideUnresolved", "servers.hideUnresolved", "Çözümlenmeyenleri gizle", "Hide unresolved hosts"),
    ("serversClearFilters", "servers.clearFilters", "Filtreleri temizle", "Clear Filters"),
    ("serversEmptyTitle", "servers.empty.title", "Henüz sunucu yok", "No servers yet"),
    ("serversEmptyBody", "servers.empty.body", "CID ve ban durumunu izlemek için alan adı veya IP:port ile sunucu ekleyin.", "Add a server by host name or IP:port to track its CID and ban status."),
    ("serversColumnCID", "servers.column.cid", "CID", "CID"),
    ("serversColumnInfo", "servers.column.info", "Harita · Oyuncu · Ping", "Map · Players · Ping"),
    ("serversColumnBan", "servers.column.ban", "Ban durumu", "Ban status"),
    ("serversChecksOff", "servers.checksOff", "Ban kontrolleri kapalı. Ayarlar › Genel bölümünden açın.", "Ban checks are off. Turn them on in Settings › General."),
    ("serversOpenSettings", "servers.openSettings", "Ayarları aç…", "Open Settings…"),
    ("serversRowMenu", "servers.rowMenu", "Diğer işlemler", "More actions"),
    ("banCellChecksOff", "ban.cell.checksOff", "Kontrol kapalı", "Checks off"),
    ("banCellChecksOffDetail", "ban.cell.checksOffDetail", "Ayarlarda kapalı", "Disabled in Settings"),
    ("fixShowFor", "fix.showFor", "%@ için çözümler", "Fixes for %@"),
    ("reasonsAllActions", "reasons.allActions", "Tüm işlemler", "All Actions"),
    ("reasonsCopySuggestions", "reasons.copySuggestions", "Önerileri kopyala", "Copy Suggestions"),
    ("reasonsEmptyTitle", "reasons.empty.title", "Sorun bulunamadı", "No issues found"),
    ("reasonsEmptyBody", "reasons.empty.body", "Kontrol edilen hiçbir sunucuda banlı değilsiniz.", "You're not banned on any checked server."),
    ("reasonsLoading", "reasons.loading", "Analiz ediliyor…", "Analyzing…"),
    ("reasonsNoActions", "reasons.noActions", "Şu an önerilen işlem yok.", "No actions are suggested right now."),
    ("severityBan", "severity.ban", "Yasak", "Ban"),
    ("severityError", "severity.error", "Hata", "Error"),
    ("severityRisk", "severity.risk", "Uyarı", "Risk"),
    ("severityInfo", "severity.info", "Bilgi", "Info"),
    ("diffRemoved", "diff.removed", "Silindi", "Removed"),
    ("diffAdded", "diff.added", "Eklendi", "Added"),
    # Settings redesign (Claude Design handoff, S1–S15)
    ("settingsSectionBanChecks", "settings.section.banChecks", "Ban kontrolleri", "Ban checks"),
    ("settingsBanCheckAuto", "settings.banCheck.auto", "Ban durumunu otomatik kontrol et", "Check ban status automatically"),
    ("settingsBanCheckCaption", "settings.banCheck.caption", "Her yenilemede sunucular CID'niz ve genel IP adresinizle sorgulanır. Kapalıyken ban paketi gönderilmez.", "Every refresh asks each server about your CID and public IP. While off, no ban packets are sent."),
    ("settingsNotificationsAllow", "settings.notifications.allow", "Bildirimlere izin ver", "Allow notifications"),
    ("settingsNotificationsCaption", "settings.notifications.caption", "macOS Bildirim Merkezi üzerinden gönderilir.", "Delivered through macOS Notification Center."),
    ("settingsNotificationsOffNote", "settings.notifications.offNote", "Alt seçenekler bildirimler açıkken geçerlidir.", "These options apply while notifications are on."),
    ("settingsQuietCaption", "settings.quietHours.caption", "Bu aralıkta bildirim gönderilmez; geçmiş yine yazılır. Gece yarısını aşabilir.", "No notifications in this range; history is still written. May cross midnight."),
    ("settingsSectionLanguage", "settings.section.language", "Dil", "Language"),
    ("settingsLanguageLabel", "settings.language.label", "Uygulama dili", "App language"),
    ("settingsLanguageCaption", "settings.language.caption", "Hemen uygulanır. “Sistem”, macOS Dil ve Bölge ayarını izler. Dock ve menü çubuğundaki uygulama adı sistem dilinde kalır.", "Applies immediately. “System” follows macOS Language & Region. The app name in the Dock and menu bar stays in the system language."),
    ("settingsSectionApp", "settings.section.app", "Uygulama", "App"),
    ("settingsDataRootCaption", "settings.dataRoot.caption", "Xash3D verilerinin okunduğu klasör; uygulama oyun dosyalarına yazmaz.", "Folder the Xash3D data is read from; the app never writes game files."),
    ("settingsChange", "settings.change", "Değiştir…", "Change…"),
    ("settingsTransfer", "settings.transfer", "Ayar aktarımı", "Settings transfer"),
    ("settingsDiagnostics", "settings.diagnostics", "Teşhis", "Diagnostics"),
    ("settingsOpenHistory", "settings.openHistory", "Geçmişi Aç", "Open History"),
    ("settingsSectionReset", "settings.section.reset", "Sıfırlama", "Reset"),
    ("settingsResetCaption", "settings.reset.caption", "Bu işlemler onay ister ve geri alınamaz.", "These actions ask for confirmation and can't be undone."),
    ("settingsResetSettings", "settings.resetSettings", "Ayarları Sıfırla…", "Reset Settings…"),
    ("settingsResetSettingsCaption", "settings.resetSettings.caption", "Tercihleri varsayılana döndürür. Sunucular, kimlik geçmişi, veri kökü ve oyun klasörü korunur.", "Restores the default preferences. Servers, identity history, the data root and the game folder are kept."),
    ("settingsErase", "settings.erase", "Tüm Verileri Sil…", "Erase All Data…"),
    ("settingsEraseCaption", "settings.erase.caption", "Uygulama klasöründeki sunucuları, kimlik geçmişini, metrikleri ve yedekleri kaldırır. Oyun dosyalarına dokunulmaz.", "Removes servers, identity history, metrics and backups from the app's folder. Game files are not touched."),
    ("resetConfirmTitle", "reset.confirm.title", "Tüm ayarlar sıfırlansın mı?", "Reset all settings?"),
    ("resetConfirmBody", "reset.confirm.body", "Tercihler varsayılana döner. Sunucular, favoriler ve kimlik geçmişi korunur.", "Preferences return to their defaults. Servers, favorites and identity history are kept."),
    ("resetConfirmAction", "reset.confirm.action", "Ayarları Sıfırla", "Reset Settings"),
    ("resetDone", "reset.done", "Ayarlar sıfırlandı.", "Settings were reset."),
    ("eraseConfirmTitle", "erase.confirm.title", "Tüm veriler silinsin mi?", "Erase all data?"),
    ("eraseConfirmBody", "erase.confirm.body", "%@ sunucu, kimlik geçmişi ve %@ yedek şu konumdan kaldırılır: %@. Bu işlem geri alınamaz.", "This removes %@ servers, identity history and %@ backups from %@. It can't be undone."),
    ("eraseExportFirst", "erase.exportFirst", "Önce ayarları dışa aktar", "Export settings first"),
    ("eraseConfirmAction", "erase.confirm.action", "Tüm Verileri Sil", "Erase All Data"),
    ("eraseBusy", "erase.busy", "Güncelleme sürerken veriler silinemez.", "Data can't be erased while an update is running."),
    ("eraseFailed", "erase.failed", "Veriler silinemedi: %@", "Could not erase the data: %@"),
    ("eraseIncomplete", "erase.incomplete", "Veriler tamamen silinemedi: %@ öğe silindi, kalanlar: %@. Uygulama diskte kalan verilerle yeniden yüklendi.", "Not all data could be erased: %@ items were removed, still there: %@. The app reloaded what is left on disk."),
    ("eraseDone", "erase.done", "Tüm veriler silindi.", "All data was erased."),
    ("eraseExportCancelled", "erase.exportCancelled", "Dışa aktarma yapılmadı; hiçbir şey silinmedi.", "Nothing was exported, so nothing was erased."),
    ("updatesVersionBuild", "updates.versionBuild", "Sürüm %@ (%@)", "Version %@ (%@)"),
    ("updatesVersion", "updates.version", "Sürüm %@", "Version %@"),
    ("updatesAvailableTitle", "updates.available.title", "%@ sürümü hazır", "Version %@ is available"),
    ("updatesDownloadAndInstall", "updates.downloadAndInstall", "İndir ve Kur…", "Download & Install…"),
    ("updatesDownloadingTitle", "updates.downloading.title", "%@ indiriliyor…", "Downloading %@…"),
    ("updatesDownloadedOf", "updates.downloadedOf", "%@ / %@ indirildi", "%@ of %@"),
    ("updatesUpToDateTitle", "updates.upToDate.title", "Cybokron Oyuncu Kimlik Kartı güncel", "Cybokron Player Identity is up to date"),
    ("updatesUpToDateBody", "updates.upToDate.body", "%@ en son sürüm.", "Version %@ is the latest release."),
    ("updatesCheckFailedTitle", "updates.checkFailed.title", "Güncellemeler denetlenemedi", "Couldn't check for updates"),
    ("updatesInstallFailedTitle", "updates.installFailed.title", "Güncelleme kurulamadı", "The update couldn't be installed"),
    ("updatesReadyTitle", "updates.ready.title", "%@ kurulmaya hazır", "Version %@ is ready to install"),
    ("updatesNeverBody", "updates.never.body", "Güncellemeleri görmek için Şimdi denetle'ye basın.", "Press Check Now to look for updates."),
    ("updatesCancelledBody", "updates.cancelled.body", "Hiçbir şey değiştirilmedi; istediğinizde yeniden indirebilirsiniz.", "Nothing was changed; you can download it again at any time."),
    ("updatesSectionAutomatic", "updates.section.automatic", "Otomatik güncellemeler", "Automatic updates"),
    ("updatesAutoCheckCaption", "updates.autoCheck.caption", "Açılışta en fazla günde bir kez, uygulama açıkken 6 saatte bir.", "At launch at most once a day, and every 6 hours while the app is open."),
    ("updatesAutoDownloadLabel", "updates.autoDownload.label", "Güncellemeleri otomatik indir", "Download updates automatically"),
    ("updatesAutoDownloadCaption", "updates.autoDownload.caption", "Ne zaman kurulacağına yine siz karar verirsiniz.", "You still choose when to install."),
    ("updatesBadgeInstalled", "updates.badge.installed", "Kurulu", "Installed"),
    ("updatesBadgeAvailable", "updates.badge.available", "Yeni", "Available"),
    ("updatesBadgeDownloading", "updates.badge.downloading", "İndiriliyor", "Downloading"),
    ("updatesDowngradeButton", "updates.downgradeButton", "Bu Sürüme Dön…", "Downgrade…"),
    ("updatesInstallButton", "updates.installButton", "Yükle…", "Install…"),
    ("updatesBackupNote", "updates.backupNote", "Sürüm düşürmeden önce kayıt, kimlik geçmişi ve tercihler uygulama klasöründe updates/backups/ altına yedeklenir. Yeni sürümlerin oluşturduğu ayarlar sıfırlanabilir.", "Before a downgrade, the record, identity history and preferences are backed up to updates/backups/ in the app's folder. Settings created by newer versions may be reset."),
    ("exportBody", "export.body", "Nelerin dahil edileceğini seçin. Dosya başka bir Mac'e aktarılabilir.", "Choose what to include. The file can be imported on another Mac."),
    ("exportRowPreferences", "export.row.preferences", "Tercihler", "Preferences"),
    ("exportRowPreferencesCaption", "export.row.preferences.caption", "%@ değer · her zaman dahil", "%@ values · always included"),
    ("exportRowServers", "export.row.servers", "Sunucu listesi", "Server list"),
    ("exportRowServersCaption", "export.row.servers.caption", "%@ sunucu, %@ bölüm · favoriler, izleme listesi ve notlar dahil", "%@ servers in %@ sections · favorites, watch list and notes included"),
    ("exportRowHistory", "export.row.history", "Kimlik geçmişi ve CID'ler", "Identity history and CIDs"),
    ("exportRowHistoryCaption", "export.row.history.caption", "Dışa aktarılmaz: sunucularda sizi tanımlarlar.", "Never exported: they identify you on servers."),
    ("exportFileLabel", "export.fileLabel", "Dosya", "File"),
    ("importBody", "import.body", "İçe aktarmadan önce nelerin değişeceğini inceleyin.", "Review what will change before importing."),
    ("importMeta", "import.meta", "%@ sürümünden · %@ · %@", "Exported from %@ · %@ · %@"),
    ("importChooseOther", "import.chooseOther", "Seç…", "Choose…"),
    ("importRowPreferencesValue", "import.row.preferences.value", "%@ değer · %@ farklı", "%@ values · %@ differ"),
    ("importRowServers", "import.row.servers", "Sunucular", "Servers"),
    ("importRowServersValue", "import.row.servers.value", "%@ · %@ yeni, %@ eşleşen", "%@ · %@ new, %@ matched"),
    ("importRowInvalid", "import.row.invalid", "Geçersiz satır veya değer", "Invalid rows or values"),
    ("importRowInvalidValue", "import.row.invalid.value", "%@ · atlanır", "%@ · skipped"),
    ("importRowHistory", "import.row.history", "Kimlik geçmişi", "Identity history"),
    ("importNotInFile", "import.notInFile", "Dosyada yok", "Not in file"),
    ("importModeLabel", "import.modeLabel", "Öğe zaten varsa", "When items already exist"),
    ("a11yUpdateProgress", "a11y.updateProgress", "İndirme ilerlemesi", "Download progress"),
    # §48 History, Ban Matrix and Metrics windows.
    ("historyEmptyBody", "history.empty.body", "Durum değişiklikleri, ban sonuçları ve düzeltmeler bir kontrolden sonra burada görünür.", "Status changes, ban results and fixes appear here after a check."),
    ("historyEmptyFilteredBody", "history.emptyFiltered.body", "Başka bir tür veya sunucu seçin ya da filtreleri temizleyin.", "Choose another type or server, or clear the filters."),
    ("historyFilterValue", "history.filter.value", "%@: %@", "%@: %@"),
    ("historyColumnEvent", "history.column.event", "Olay", "Event"),
    ("historyColumnTime", "history.column.time", "Zaman", "Time"),
    ("banMatrixEmptyBody", "banMatrix.empty.body", "Ban durumlarını burada karşılaştırmak için ana pencereden sunucu ekleyin.", "Add servers in the main window to compare their ban status here."),
    ("metricsOffline", "metrics.offline", "Çevrimdışı", "Offline"),
    ("metricsA11ySummary", "metrics.a11ySummary", "%@ nokta, en düşük %@, en yüksek %@", "%@ points, lowest %@, highest %@"),
    # §49 full data backup / restore + automatic backups
    ("fullBackupTitle", "fullBackup.title", "Tam veri yedeği", "Full data backup"),
    ("fullBackupCaption", "fullBackup.caption", "Kayıt, sunucular, kimlik geçmişi, metrikler ve izleme durumu tek bir ZIP dosyasına yazılır. Oyun dosyaları, config yedekleri ve güncelleme dosyaları dahil edilmez.", "The record, servers, identity history, metrics and watch state go into one ZIP file. Game files, config backups and update files are not included."),
    ("fullBackupCreate", "fullBackup.create", "Tüm verileri yedekle…", "Back Up All Data…"),
    ("fullBackupRestore", "fullBackup.restore", "Yedekten geri yükle…", "Restore from Backup…"),
    ("fullBackupAuto", "fullBackup.auto", "Otomatik yedekler", "Automatic backups"),
    ("fullBackupAutoCaption", "fullBackup.auto.caption", "Açılışta günde en fazla bir kez uygulama klasöründeki backups/ altına; içerik değişmediyse yazılmaz, en fazla 5 dosya saklanır.", "At launch, at most once a day, to backups/ in the app's folder; skipped when nothing changed, at most 5 files are kept."),
    ("fullBackupAutoLast", "fullBackup.auto.last", "Son otomatik yedek: %@", "Last automatic backup: %@"),
    ("fullBackupAutoNone", "fullBackup.auto.none", "Henüz otomatik yedek yok.", "No automatic backup yet."),
    ("fullBackupSaved", "fullBackup.saved", "Yedek kaydedildi: %@", "Backup saved: %@"),
    ("fullBackupFailed", "fullBackup.failed", "Yedek oluşturulamadı: %@", "The backup could not be created: %@"),
    ("backupNothing", "fullBackup.nothing", "Yedeklenecek veri yok.", "There is no data to back up."),
    ("fullBackupSummary", "fullBackup.summary", "%@ sunucu · %@ geçmiş satırı · %@ metrik satırı", "%@ servers · %@ history lines · %@ metric lines"),
    ("fullBackupSkipped", "fullBackup.skipped", "%@ dosya okunamadığı için atlandı (%@); bu yedek eksik.", "%@ files could not be read and were skipped (%@); this backup is incomplete."),
    ("fullBackupDroppedLines", "fullBackup.droppedLines", "%@: %@ bozuk satır yedeğe alınmadı.", "%@: %@ damaged lines were left out."),
    ("fullRestoreTitle", "fullRestore.title", "Yedekten Geri Yükle", "Restore from Backup"),
    ("fullRestoreBody", "fullRestore.body", "Geri yüklemeden önce yedeğin içeriğini inceleyin.", "Review the backup before restoring it."),
    ("fullRestoreCreated", "fullRestore.created", "Yedek tarihi", "Backup date"),
    ("fullRestoreRecordSaved", "fullRestore.recordSaved", "Kayıt tarihi", "Record saved"),
    ("fullRestoreNoRecord", "fullRestore.noRecord", "Kayıt yok", "No record"),
    ("fullRestoreMetrics", "fullRestore.metrics", "Metrikler", "Metrics"),
    ("fullRestoreWatched", "fullRestore.watched", "İzlenen sunucular", "Watched servers"),
    ("fullRestoreVersion", "fullRestore.version", "Sürüm", "Version"),
    ("fullRestoreLines", "fullRestore.lines", "%@ satır", "%@ lines"),
    ("fullRestoreVersionSame", "fullRestore.version.same", "%@ · bu sürüm", "%@ · this version"),
    ("fullRestoreVersionOlder", "fullRestore.version.older", "%@ · eski sürüm, uyumlu", "%@ · older version, compatible"),
    ("fullRestoreVersionNewer", "fullRestore.version.newer", "%@ · daha yeni sürüm", "%@ · newer version"),
    ("fullRestoreNewerNote", "fullRestore.newerNote", "Yedek daha yeni bir sürümden; bu sürümün tanımadığı alanlar yok sayılır.", "The backup comes from a newer version; fields this version doesn't know are ignored."),
    ("fullRestoreMissingNote", "fullRestore.missingNote", "Bu yedek eksik: %@ yedek alınırken okunamamıştı. Geri yükleme bu dosyaların mevcut sürümlerini siler.", "This backup is incomplete: %@ could not be read when it was made. The restore removes the current versions of these files."),
    ("fullRestoreUnsavedNote", "fullRestore.unsavedNote", "Kaydedilmemiş değişiklikleriniz var; önce kaydetmezseniz geri yüklemede kaybolurlar.", "You have unsaved changes; they are lost in the restore unless you save them first."),
    ("fullRestoreSaveFirst", "fullRestore.saveFirst", "Önce kaydet (önceki veri yedeğine dahil edilir)", "Save first (included in the backup of the current data)"),
    ("fullRestoreNote", "fullRestore.note", "Mevcut kayıt, geçmiş, metrikler ve izleme durumu bu yedekle değiştirilir. Önce mevcut veriler backups/ altına yedeklenir.", "The current record, history, metrics and watch state are replaced by this backup. The current data is backed up to backups/ first."),
    ("fullRestoreAction", "fullRestore.action", "Geri Yükle…", "Restore…"),
    ("fullRestoreConfirmTitle", "fullRestore.confirm.title", "Veriler geri yüklensin mi?", "Restore the data?"),
    ("fullRestoreConfirmBody", "fullRestore.confirm.body", "Mevcut veriler önce backups/ altına yedeklenir, ardından %@ tarihli yedekteki %@ sunucu ve geçmiş yerine konur.", "The current data is backed up to backups/ first; then the backup of %@ with %@ servers and the history replaces it."),
    ("fullRestoreConfirmAction", "fullRestore.confirm.action", "Geri Yükle", "Restore"),
    ("fullRestoreWorking", "fullRestore.working", "Geri yükleniyor…", "Restoring…"),
    ("fullRestoreDone", "fullRestore.done", "Veriler geri yüklendi.", "The data was restored."),
    ("fullRestoreDoneBackup", "fullRestore.done.backup", "Önceki veriler: %@", "Previous data: %@"),
    ("fullRestoreDoneNoBackup", "fullRestore.done.noBackup", "Önceden veri yoktu; ek yedek gerekmedi.", "There was no previous data to back up."),
    ("fullRestoreDoneKept", "fullRestore.done.kept", "Yedeğe alınamayan önceki dosyalar şurada saklandı: %@", "Previous files that could not be backed up were kept in: %@"),
    ("fullRestoreFailedTitle", "fullRestore.failed.title", "Geri yükleme yapılmadı", "Nothing was restored"),
    ("fullRestoreKept", "fullRestore.kept", "Mevcut verileriniz değiştirilmedi.", "Your current data was not changed."),
    ("fullRestoreIncompleteTitle", "fullRestore.incomplete.title", "Geri yükleme tamamlanamadı", "The restore could not be completed"),
    ("fullRestoreCheckData", "fullRestore.checkData", "Mevcut veriler eksik olabilir. O klasördeki previous/ dosyalarını uygulama klasörüne geri kopyalayın; klasör kendiliğinden silinmez.", "The current data may be incomplete. Copy the files in that folder's previous/ back to the app's folder; the folder is never removed automatically."),
    ("restoreErrorUnreadable", "fullRestore.error.unreadable", "Yedek dosyası açılamadı: ZIP bozuk veya bu uygulamanın yedeği değil.", "The backup file could not be opened: the ZIP is damaged or not a backup of this app."),
    ("restoreErrorTooLarge", "fullRestore.error.tooLarge", "Yedek dosyası çok büyük.", "The backup file is too large."),
    ("restoreErrorUnexpected", "fullRestore.error.unexpected", "Yedekte beklenmeyen bir dosya var: %@", "The backup contains an unexpected file: %@"),
    ("restoreErrorNoManifest", "fullRestore.error.noManifest", "Yedekte manifest.json yok.", "The backup has no manifest.json."),
    ("restoreErrorManifest", "fullRestore.error.manifest", "manifest.json bozuk veya yedekteki dosyalarla eşleşmiyor.", "manifest.json is damaged or doesn't match the files in the backup."),
    ("restoreErrorSchema", "fullRestore.error.schema", "Bu yedek biçimi (şema %@) desteklenmiyor.", "This backup format (schema %@) isn't supported."),
    ("restoreErrorFile", "fullRestore.error.file", "Yedekteki %@ bozuk.", "%@ in the backup is damaged."),
    ("restoreErrorRecordSchema", "fullRestore.error.recordSchema", "Yedekteki kayıt bu sürümde okunamıyor (şema %@).", "This version can't read the record in the backup (schema %@)."),
    ("restoreErrorUpdate", "fullRestore.error.update", "Güncelleme sürerken geri yükleme yapılamaz.", "Data can't be restored while an update is running."),
    ("restoreErrorBusy", "fullRestore.error.busy", "Başka bir veri işlemi sürüyor.", "Another data operation is running."),
    ("restoreErrorWrite", "fullRestore.error.write", "Dosyalar yerine konamadı: %@", "The files could not be put in place: %@"),
    ("restoreErrorRollback", "fullRestore.error.rollback", "Dosyalar yerine konamadı (%@) ve önceki dosyaların hepsi geri konamadı. Önceki dosyaların kopyası şurada: %@", "The files could not be put in place (%@) and not every previous file could be put back. A copy of the previous files is in: %@"),
    ("restoreErrorSave", "fullRestore.error.save", "Geri yüklemeden önce kaydedilemedi; hiçbir şey geri yüklenmedi. %@", "Saving before the restore failed; nothing was restored. %@"),
    ("restoreErrorPreBackup", "fullRestore.error.preBackup", "Mevcut veriler yedeklenemedi: %@", "The current data could not be backed up: %@"),
    # Failures that used to be silent: automatic backups, reminders, restore relaunch, update errors, writes.
    ("fullBackupAutoFailed", "fullBackup.auto.failed", "Son otomatik yedek başarısız: %@", "The last automatic backup failed: %@"),
    ("settingsNotificationsDenied", "settings.notifications.denied", "Bildirim izni yok: macOS bu uygulamanın bildirimlerine izin vermiyor. Sistem Ayarları > Bildirimler'den izin verin; itiraz hatırlatmaları o zamana kadar bekler.", "No notification permission: macOS does not allow notifications from this app. Allow them in System Settings > Notifications; appeal reminders wait until then."),
    ("watchStateSaveFailed", "watch.stateSaveFailed", "İzleme durumu kaydedilemedi: %@. Yeniden açılışta aynı değişiklikler tekrar bildirilebilir.", "The watch state could not be saved: %@. The same changes may be notified again after a relaunch."),
    ("restoreRelaunch", "restore.relaunch", "Yeniden başlat", "Relaunch"),
    ("restoreRestoredRelaunch", "restore.restoredRelaunch", "Yedek geri yüklendi; geçerli olması için uygulamayı yeniden başlatın.", "The backup was restored; relaunch the app for it to take effect."),
    ("restoreRelaunchFailed", "restore.relaunchFailed", "Uygulama yeniden başlatılamadı: %@", "The app could not relaunch: %@"),
    ("updateErrorCancelledByUser", "update.error.cancelledByUser", "Kurulum iptal edildi: yönetici onayı verilmedi; hiçbir şey değiştirilmedi.", "The installation was cancelled: administrator approval was not given; nothing was changed."),
    ("updateErrorAdminPrompt", "update.error.adminPrompt", "Yönetici onayı istenemedi (osascript başlatılamadı); hiçbir şey değiştirilmedi.", "Administrator approval could not be requested (osascript did not start); nothing was changed."),
    ("updateErrorRolledBackCopy", "update.error.rolledBackCopy", "Kurulum başarısız oldu; önceki sürüm geri yüklendi. Yedeğin kopyası: %@", "The installation failed; the previous version was restored. Copy of the backup: %@"),
    ("updateErrorNotRolledBack", "update.error.notRolledBack", "Kurulum başarısız oldu ve önceki sürüm geri yüklenemedi; yedeği de bulunamadı. Uygulamayı yeniden indirip kurun.", "The installation failed and the previous version could not be restored; no backup was found either. Download and install the app again."),
    ("metricsWriteFailed", "metrics.writeFailed", "Son %@ saatte ölçüm örnekleri yazılamadı (%@ başarısız deneme): %@", "Samples could not be written in the last %@ hours (%@ failed attempts): %@"),
    # Backups and updater hardening: background work, tool time limits, Gatekeeper, unusable data.
    ("updateStatusBackingUp", "update.status.backingUp", "Veriler yedekleniyor…", "Backing up the data…"),
    ("updateErrorGatekeeper", "update.error.gatekeeper", "Gatekeeper uygulamayı kabul etmedi (notarize edilmemiş veya imzası geçersiz); kurulum yapılmadı.", "Gatekeeper did not accept the app (not notarized or invalid signature); nothing was installed."),

    # §58 verification and backup fixes (v3.7)
    ("updateNoticeSpctlUnavailable", "update.notice.spctlUnavailable", "Gatekeeper denetimi (spctl) bu ortamda çalıştırılamadı; güncelleme codesign imzası, ekip kimliği, paket kimliği ve sürümle doğrulandı.", "The Gatekeeper check (spctl) could not run here; the update was verified by its code signature, team ID, bundle ID and version."),
    ("updateStatusAwaitingBackup", "update.status.awaitingBackup", "%@ dosya yedeklenemedi; onayınız bekleniyor.", "%@ file(s) could not be backed up; waiting for your confirmation."),
    ("updatePartialBackupTitle", "update.partialBackup.title", "%@ dosya yedeklenemedi", "%@ file(s) could not be backed up"),
    ("updatePartialBackupMessage", "update.partialBackup.message", "Güncelleme öncesi yedeğe giremeyen dosyalar:\n%@\n\nGüncelleme yine de sürsün mü? Vazgeçerseniz uygulama değişmez.", "These files could not go into the backup before the update:\n%@\n\nContinue the update anyway? If you cancel, the app stays unchanged."),
    ("updatePartialBackupMore", "update.partialBackup.more", "… ve %@ dosya daha", "… and %@ more"),
    ("updatePartialBackupContinue", "update.partialBackup.continue", "Yine de Güncelle", "Update Anyway"),
    ("updatePartialBackupDeclined", "update.partialBackup.declined", "%@ dosya yedeklenemedi ve güncelleme onaylanmadı", "%@ file(s) could not be backed up and the update was not confirmed"),
    ("backupSkipUnreadable", "backup.skip.unreadable", "okunamadı", "unreadable"),
    ("updateErrorTimeout", "update.error.timeout", "%@ yanıt vermedi ve durduruldu; kurulum yapılmadı.", "%@ did not respond and was stopped; nothing was installed."),
    ("fullRestoreWorkingBackup", "fullRestore.working.backup", "Mevcut veriler yedekleniyor…", "Backing up the current data…"),
    ("backupNoUsableData", "fullBackup.noUsableData", "%@ dosya okunamadı (%@); yedek oluşturulamadı.", "%@ files could not be read (%@); no backup was created."),
    # §55 accessibility and keyboard
    ("helpSearch", "help.search", "Sunucularda ara (⌘F)", "Search servers (⌘F)"),
    ("a11yFindServers", "a11y.findServers", "Sunucularda ara", "Search Servers"),
    ("a11yServerTableHint", "a11y.serverTable.hint", "↑/↓ ile sunucu seçin, Return ile ayrıntıları açın, Esc ile seçimi kaldırın.", "Use ↑/↓ to select a server, Return to open its details and Esc to clear the selection."),
    ("a11yStatus", "a11y.status", "Durum", "Status"),
    ("a11yOn", "a11y.on", "Açık", "On"),
    ("a11yOff", "a11y.off", "Kapalı", "Off"),
    ("a11yChipValue", "a11y.chip.value", "%@ sunucu, %@", "%@ servers, %@"),
    ("a11yServerNotifications", "a11y.serverNotifications", "Özel bildirim ayarı: %@", "Custom notifications: %@"),
    # §56 per-server notification thresholds
    ("serverNotifyTitle", "serverNotify.title", "Bildirimler", "Notifications"),
    ("serverNotifyDescription", "serverNotify.description", "Bu sunucu için genel bildirim ayarlarının üzerine yazar. Eşiğin altında kalan olaylar bildirilmez, ama geçmişe yine yazılır.", "Overrides the general notification settings for this server. Events below a threshold are not notified but are still written to the history."),
    ("serverNotifyMode", "serverNotify.mode", "Bildirim modu", "Notification mode"),
    ("serverNotifyModeInherit", "serverNotify.mode.inherit", "Genel ayarları kullan", "Use general settings"),
    ("serverNotifyModeAll", "serverNotify.mode.all", "Tüm değişiklikler", "All changes"),
    ("serverNotifyModeBansOnly", "serverNotify.mode.bansOnly", "Yalnız ban olayları", "Ban events only"),
    ("serverNotifyModeOff", "serverNotify.mode.off", "Kapalı", "Off"),
    ("serverNotifyPing", "serverNotify.ping", "Ping eşiği (ms)", "Ping threshold (ms)"),
    ("serverNotifyPingHint", "serverNotify.pingHint", "Ping bu değerden yüksekse çevrimiçi ve harita bildirimleri gönderilmez. Boş veya 0 = kapalı.", "Online and map notifications are not sent while the ping is above this value. Empty or 0 = off."),
    ("serverNotifyPlayers", "serverNotify.players", "En az oyuncu", "Minimum players"),
    ("serverNotifyPlayersHint", "serverNotify.playersHint", "Sunucudaki oyuncu sayısı bunun altındaysa çevrimiçi ve harita bildirimleri gönderilmez. Boş veya 0 = kapalı.", "Online and map notifications are not sent while fewer players are on the server. Empty or 0 = off."),
    ("serverNotifyQuiet", "serverNotify.quiet", "Sessiz saatler", "Quiet hours"),
    ("serverNotifyQuietInherit", "serverNotify.quiet.inherit", "Genel ayarı kullan", "Use general setting"),
    ("serverNotifyQuietOn", "serverNotify.quiet.on", "Bu sunucuda uygula", "Apply to this server"),
    ("serverNotifyQuietOff", "serverNotify.quiet.off", "Bu sunucuda uygulama", "Don't apply to this server"),
    ("serverNotifyThresholdNote", "serverNotify.thresholdNote", "Eşikler yalnız izlenen sunucuların çevrimiçi ve harita bildirimlerine uygulanır; ban ve erişilemez bildirimleri eşikten etkilenmez.", "Thresholds apply only to the online and map notifications of watched servers; ban and unreachable notifications are never held back by a threshold."),
    ("serverNotifyNotANumber", "serverNotify.error.notANumber", "Yalnız tam sayı girin (boş veya 0 = kapalı).", "Enter a whole number (empty or 0 = off)."),
    ("serverNotifyTooLarge", "serverNotify.error.tooLarge", "En fazla %@ olabilir.", "Must be at most %@."),

    # §61 multiple profiles (v3.7)
    ("profilesTitle", "profiles.title", "Profiller", "Profiles"),
    ("profilesCaption", "profiles.caption", "Her profilin kendi veri kökü ve gamedir'i vardır. Sunucu listesi tüm profillerde ortaktır; geçmiş ve metrikler profille etiketlenir.", "Each profile has its own data root and gamedir. The server list is shared by every profile; history and metrics are tagged with the profile."),
    ("profilesPicker", "profiles.picker", "Profil: %@", "Profile: %@"),
    ("profilesPickerHelp", "profiles.picker.help", "Aktif profili değiştir", "Switch the active profile"),
    ("profilesManage", "profiles.manage", "Profilleri Yönet…", "Manage Profiles…"),
    ("profilesActive", "profiles.active", "Aktif", "Active"),
    ("profilesDefault", "profiles.default", "Varsayılan", "Default"),
    ("profilesAdd", "profiles.add", "Profil Ekle…", "Add Profile…"),
    ("profilesActivate", "profiles.activate", "Etkinleştir", "Activate"),
    ("profilesRename", "profiles.rename", "Yeniden Adlandır…", "Rename…"),
    ("profilesMakeDefault", "profiles.makeDefault", "Varsayılan Yap", "Make Default"),
    ("profilesDelete", "profiles.delete", "Sil…", "Delete…"),
    ("profilesActions", "profiles.actions", "Profil işlemleri", "Profile actions"),
    ("profilesAddTitle", "profiles.add.title", "Yeni profil", "New profile"),
    ("profilesRenameTitle", "profiles.rename.title", "Profili yeniden adlandır", "Rename profile"),
    ("profilesFieldName", "profiles.field.name", "Ad", "Name"),
    ("profilesGamedirPlaceholder", "profiles.gamedir.placeholder", "Boş bırakılırsa otomatik seçilir", "Leave empty to choose automatically"),
    ("profilesGamedirAuto", "profiles.gamedir.auto", "otomatik", "automatic"),
    ("profilesDataRootDefault", "profiles.dataRoot.default", "Varsayılan veri kökü", "Default data root"),
    ("profilesDataRootReset", "profiles.dataRoot.reset", "Varsayılanı Kullan", "Use Default"),
    ("profilesDeleteTitle", "profiles.delete.title", "“%@” profili silinsin mi?", "Delete the “%@” profile?"),
    ("profilesDeleteMessage", "profiles.delete.message", "Bu işlem geri alınamaz. Sunucu listesi, geçmiş ve metrikler korunur.", "This can't be undone. The server list, history and metrics are kept."),
    ("profilesDeleteActiveNote", "profiles.delete.activeNote", "Bu aktif profil; silinince varsayılan profile dönülür.", "This is the active profile; the default profile becomes active after deleting it."),
    ("profilesGameRunningNote", "profiles.gameRunning.note", "Oyun çalışıyor: profil değişimi salt okunur.", "The game is running: profile switching is read-only."),
    ("profilesErrorTitle", "profiles.error.title", "Profil değiştirilemedi", "Couldn't change the profile"),
    ("profilesErrorNameEmpty", "profiles.error.nameEmpty", "Profil adı boş olamaz.", "The profile name can't be empty."),
    ("profilesErrorDuplicate", "profiles.error.duplicate", "Bu veri kökü ve gamedir için zaten bir profil var.", "A profile already uses this data root and gamedir."),
    ("profilesErrorLastProfile", "profiles.error.lastProfile", "En az bir profil kalmalı.", "At least one profile must remain."),
    ("profilesErrorGameRunning", "profiles.error.gameRunning", "Oyun çalışırken profil değiştirilemez (yapılandırma yazımı riski). Oyunu kapatıp yeniden deneyin.", "The profile can't be changed while the game is running (it could write the configuration). Quit the game and try again."),
    ("profilesErrorNotFound", "profiles.error.notFound", "Profil bulunamadı.", "Profile not found."),
    ("profilesErrorBusy", "profiles.error.busy", "Bir veri işlemi sürerken profiller değiştirilemez.", "Profiles can't be changed while a data operation is running."),
    ("diagnoseAction", "diagnose.action", "Bağlantıyı teşhis et", "Diagnose Connection"),
    ("diagnoseHelp", "diagnose.help", "Bağlantıyı teşhis et (⌘D)", "Diagnose the connection (⌘D)"),
    ("diagnoseTitle", "diagnose.title", "Bağlantı teşhisi", "Connection diagnosis"),
    ("diagnoseIntro", "diagnose.intro", "DNS, A2S_INFO, getchallenge ve connect 49 sondaları sırayla çalışır; sunucu kaydı değişmez.", "Runs the DNS, A2S_INFO, getchallenge and connect 49 probes in order; the server entry is not changed."),
    ("diagnoseRunning", "diagnose.running", "Teşhis sürüyor…", "Diagnosing…"),
    ("diagnoseCancelled", "diagnose.cancelled", "Teşhis iptal edildi.", "The diagnosis was cancelled."),
    ("diagnoseStepDns", "diagnose.step.dns", "DNS çözümleme", "DNS lookup"),
    ("diagnoseStepA2sInfo", "diagnose.step.a2sInfo", "A2S_INFO (ulaşılabilirlik)", "A2S_INFO (reachability)"),
    ("diagnoseStepGetChallenge", "diagnose.step.getChallenge", "getchallenge (IP erişimi)", "getchallenge (IP access)"),
    ("diagnoseStepConnect49", "diagnose.step.connect49", "connect 49 (CID sorgusu)", "connect 49 (CID query)"),
    ("diagnoseStatusOk", "diagnose.status.ok", "Başarılı", "OK"),
    ("diagnoseStatusFailed", "diagnose.status.failed", "Başarısız", "Failed"),
    ("diagnoseStatusSkipped", "diagnose.status.skipped", "Atlandı", "Skipped"),
    ("diagnoseStatusRunning", "diagnose.status.running", "Çalışıyor", "Running"),
    ("diagnoseStatusPending", "diagnose.status.pending", "Bekliyor", "Waiting"),
    ("diagnoseDuration", "diagnose.duration", "%@ ms", "%@ ms"),
    ("diagnoseVerdict", "diagnose.verdict", "Hüküm", "Verdict"),
    ("diagnoseSteps", "diagnose.steps", "Adımlar", "Steps"),
    ("diagnoseColumnStep", "diagnose.column.step", "Adım", "Step"),
    ("diagnoseColumnStatus", "diagnose.column.status", "Durum", "Status"),
    ("diagnoseColumnDuration", "diagnose.column.duration", "Süre", "Duration"),
    ("diagnoseColumnTarget", "diagnose.column.target", "Hedef", "Target"),
    ("diagnoseColumnDetail", "diagnose.column.detail", "Ayrıntı", "Detail"),
    ("diagnoseVerdictServerOffline", "diagnose.verdict.serverOffline", "Sunucu çevrimdışı: A2S yanıtı yok veya port kapalı.", "Server offline: no A2S reply or the port is closed."),
    ("diagnoseVerdictDnsFailure", "diagnose.verdict.dnsFailure", "Sunucu adı çözülemedi (DNS).", "The server name could not be resolved (DNS)."),
    ("diagnoseVerdictTimeout", "diagnose.verdict.timeout", "Yanıt yok, ancak adres doğru çözüldü.", "No reply, although the address resolved correctly."),
    ("diagnoseVerdictProtocolMismatch", "diagnose.verdict.protocolMismatch", "Sunucu GoldSrc 48 kullanıyor: CID testi bu sunucuda yapılamaz.", "The server uses GoldSrc 48: the CID test can't be run on this server."),
    ("diagnoseVerdictIpBanned", "diagnose.verdict.ipBanned", "Sunucu bu IP'yi banlamış (getchallenge: banned).", "The server has banned this IP (getchallenge: banned)."),
    ("diagnoseVerdictCidBanned", "diagnose.verdict.cidBanned", "Sunucu bu CID'yi banlamış (connect 49).", "The server has banned this CID (connect 49)."),
    ("diagnoseVerdictRangeBanned", "diagnose.verdict.rangeBanned", "IP aralığınız (/24 veya /16) banlı.", "Your IP range (/24 or /16) is banned."),
    ("diagnoseVerdictCidUnverified", "diagnose.verdict.cidUnverified", "CID sorgusu destekleniyor ama yanıt belirsiz.", "The CID query is supported but the reply is unclear."),
    ("diagnoseVerdictVpnConflict", "diagnose.verdict.vpnConflict", "VPN çıkışı ile CID sunucusu uyuşmuyor.", "The VPN exit and the CID server don't match."),
    ("diagnoseVerdictChecksDisabled", "diagnose.verdict.checksDisabled", "Ban kontrolü kapalı; ban sondaları gönderilmedi.", "Ban checks are off; no ban probes were sent."),
    ("diagnoseVerdictNoBan", "diagnose.verdict.noBan", "Ban yok: sunucu erişilebilir, IP ve CID kabul edildi.", "No ban: the server is reachable and accepted the IP and CID."),
    ("diagnoseAdviceServerOffline", "diagnose.advice.serverOffline", "Sunucu adresini ve saatini kontrol edin, sonra tekrar deneyin.", "Check the server address and its hours, then try again."),
    ("diagnoseAdviceDnsFailure", "diagnose.advice.dnsFailure", "Adresin yazımını düzeltin; DNS sunucunuzu veya VPN'i değiştirin.", "Fix the spelling of the address; change your DNS server or VPN."),
    ("diagnoseAdviceTimeout", "diagnose.advice.timeout", "Güvenlik duvarını/VPN'i kontrol edin veya farklı bir ağ deneyin.", "Check your firewall/VPN or try a different network."),
    ("diagnoseAdviceProtocolMismatch", "diagnose.advice.protocolMismatch", "CID testi bu sunucuda yapılamaz; IP ban sonucu yine geçerlidir.", "The CID test can't be run here; the IP ban result is still valid."),
    ("diagnoseAdviceIpBanned", "diagnose.advice.ipBanned", "Unban mesajını gönderin, IP'nizi yenileyin veya VPN kullanın.", "Send the unban message, renew your IP or use a VPN."),
    ("diagnoseAdviceCidBanned", "diagnose.advice.cidBanned", "Unban mesajını (CID ve saat ile) gönderin ve sunucu yöneticisiyle iletişime geçin.", "Send the unban message (with the CID and time) and contact the server admin."),
    ("diagnoseAdviceRangeBanned", "diagnose.advice.rangeBanned", "Ağ değiştirin (mobil hotspot/VPN) veya yöneticiden unban isteyin.", "Switch networks (mobile hotspot/VPN) or ask the admin to unban you."),
    ("diagnoseAdviceCidUnverified", "diagnose.advice.cidUnverified", "Birkaç dakika sonra yeniden deneyin.", "Try again in a few minutes."),
    ("diagnoseAdviceVpnConflict", "diagnose.advice.vpnConflict", "VPN'i kapatıp açın ve tekrar deneyin.", "Turn the VPN off and on again, then try again."),
    ("diagnoseAdviceChecksDisabled", "diagnose.advice.checksDisabled", "Ayarlar'da Ban kontrolü'nü açın ve tekrar deneyin.", "Turn on Ban check in Settings and try again."),
    ("diagnoseAdviceNoBan", "diagnose.advice.noBan", "Oyunda sorun sürerse motor günlüğünü kontrol edin.", "If the game still fails, check the engine log."),
    ("diagnoseLogTitle", "diagnose.log.title", "Motor günlüğü", "Engine log"),
    ("diagnoseLogMissing", "diagnose.log.missing", "Motor günlüğü bulunamadı. Xash3D'yi -condebug ile çalıştırın.", "No engine log found. Run Xash3D with -condebug."),
    ("diagnoseLogUnreadable", "diagnose.log.unreadable", "Motor günlüğü okunamadı (%@).", "The engine log could not be read (%@)."),
    ("diagnoseLogNoMatch", "diagnose.log.noMatch", "Son 200 satırda bilinen hata kalıbı yok (%@).", "No known error pattern in the last 200 lines (%@)."),
    ("diagnoseLogOverride", "diagnose.log.override", "Hüküm motor günlüğüne dayanıyor (sonda: %@).", "The verdict comes from the engine log (probe: %@)."),
    ("diagnoseLogLine", "diagnose.log.line", "Satır %@", "Line %@"),
    ("diagnoseLogPatternCouldntConnect", "diagnose.log.pattern.couldntConnect", "Motor sunucuya bağlanamadı.", "The engine could not connect to the server."),
    ("diagnoseLogPatternServerNotResponding", "diagnose.log.pattern.serverNotResponding", "Sunucu motora yanıt vermiyor.", "The server is not answering the engine."),
    ("diagnoseLogPatternBadChallenge", "diagnose.log.pattern.badChallenge", "Sunucu challenge'ı reddetti (eski veya yanlış challenge).", "The server rejected the challenge (stale or wrong)."),
    ("diagnoseLogPatternHostError", "diagnose.log.pattern.hostError", "Motor ölümcül bir bağlantı hatası bildirdi.", "The engine reported a fatal connection error."),
    ("diagnoseLogPatternSendPacketError", "diagnose.log.pattern.sendPacketError", "Paket gönderilemedi (yerel ağ hatası).", "A packet could not be sent (local network error)."),
    ("diagnoseLogPatternConnectionReset", "diagnose.log.pattern.connectionReset", "Bağlantı sıfırlandı.", "The connection was reset."),
    ("diagnoseLogPatternInvalidCDKey", "diagnose.log.pattern.invalidCDKey", "Sunucu kimliği (CD key/CID) geçersiz saydı.", "The server rejected the identity (CD key/CID) as invalid."),
    ("diagnoseLogPatternIpBanned", "diagnose.log.pattern.ipBanned", "Motor: IP'niz banlı.", "Engine: your IP is banned."),
    ("diagnoseLogPatternBanned", "diagnose.log.pattern.banned", "Motor: banlandınız.", "Engine: you have been banned."),
    ("diagnoseCopy", "diagnose.copy", "Teşhisi kopyala", "Copy Diagnosis"),
    ("diagnoseSave", "diagnose.save", "Raporu kaydet…", "Save Report…"),
    ("diagnoseUnmasked", "diagnose.unmasked", "Maskesiz rapor (CID ve IP açık)", "Unmasked report (full CID and IP)"),
    ("diagnoseUnmaskedTitle", "diagnose.unmasked.title", "Maskesiz rapor?", "Unmasked report?"),
    ("diagnoseUnmaskedMessage", "diagnose.unmasked.message", "Rapor tam CID'nizi ve genel IP'nizi içerecek. Yalnız güvendiğiniz kişilerle paylaşın.", "The report will contain your full CID and public IP. Share it only with people you trust."),
    ("diagnoseUnmaskedConfirm", "diagnose.unmasked.confirm", "Maskesiz kullan", "Use Unmasked"),
    ("diagnoseSaveFailed", "diagnose.saveFailed", "Rapor kaydedilemedi: %@", "Could not save the report: %@"),
    ("diagnoseReportTitle", "diagnose.report.title", "Bağlantı teşhisi — %@", "Connection diagnosis — %@"),
    ("diagnoseReportApp", "diagnose.report.app", "Uygulama", "App"),
    ("diagnoseReportDate", "diagnose.report.date", "Tarih", "Date"),
    ("diagnoseReportServer", "diagnose.report.server", "Sunucu", "Server"),
    ("diagnoseReportMasked", "diagnose.report.masked", "CID ve IP maskelidir.", "CID and IP are masked."),
    ("diagnoseReportUnmaskedNote", "diagnose.report.unmaskedNote", "CID ve IP maskesizdir.", "CID and IP are not masked."),
    ("historyKindDiagnose", "history.kind.diagnose", "Bağlantı teşhisi", "Connection diagnosis"),
    ("diagnoseShortServerOffline", "diagnose.short.serverOffline", "Sunucu kapalı", "Server offline"),
    ("diagnoseShortDnsFailure", "diagnose.short.dnsFailure", "DNS hatası", "DNS failure"),
    ("diagnoseShortTimeout", "diagnose.short.timeout", "Zaman aşımı", "Timeout"),
    ("diagnoseShortProtocolMismatch", "diagnose.short.protocolMismatch", "Protokol 48", "Protocol 48"),
    ("diagnoseShortIpBanned", "diagnose.short.ipBanned", "IP ban", "IP ban"),
    ("diagnoseShortCidBanned", "diagnose.short.cidBanned", "CID ban", "CID ban"),
    ("diagnoseShortRangeBanned", "diagnose.short.rangeBanned", "Aralık banı", "Range ban"),
    ("diagnoseShortCidUnverified", "diagnose.short.cidUnverified", "CID belirsiz", "CID unclear"),
    ("diagnoseShortVpnConflict", "diagnose.short.vpnConflict", "VPN çakışması", "VPN conflict"),
    ("diagnoseShortChecksDisabled", "diagnose.short.checksDisabled", "Kontrol kapalı", "Checks off"),
    ("diagnoseShortNoBan", "diagnose.short.noBan", "Ban yok", "No ban"),
    ("diagnoseTrendTitle", "diagnose.trend.title", "Teşhis trendi", "Diagnosis trend"),
    ("diagnoseTrendWindow", "diagnose.trend.window", "Aralık", "Period"),
    ("diagnoseTrendWindowWeek", "diagnose.trend.window.week", "7 gün", "7 days"),
    ("diagnoseTrendWindowMonth", "diagnose.trend.window.month", "30 gün", "30 days"),
    ("diagnoseTrendWindowAll", "diagnose.trend.window.all", "Tümü", "All"),
    ("diagnoseTrendRuns", "diagnose.trend.runs", "%@ çalışma", "%@ runs"),
    ("diagnoseTrendLastRun", "diagnose.trend.lastRun", "Son çalışma: %@", "Last run: %@"),
    ("diagnoseTrendCount", "diagnose.trend.count", "%@ ×%@", "%@ ×%@"),
    ("diagnoseTrendStrip", "diagnose.trend.strip", "Son 10 çalışma", "Last 10 runs"),
    ("diagnoseTrendEmpty", "diagnose.trend.empty", "Bu sunucu için henüz teşhis yok", "No diagnosis for this server yet"),
    ("diagnoseTrendEmptyWindow", "diagnose.trend.emptyWindow", "Bu aralıkta teşhis yok", "No diagnosis in this period"),
    ("diagnoseTrendStart", "diagnose.trend.start", "Teşhisi başlat", "Start Diagnosis"),
    ("menuBarDiagnose", "menuBar.diagnose", "Teşhis et", "Diagnose"),
    ("menuBarDiagnoseRunning", "menuBar.diagnoseRunning", "teşhis sürüyor…", "diagnosing…"),
    ("menuBarDiagnoseResult", "menuBar.diagnoseResult", "%@ · %@ sn", "%@ · %@ s"),
    ("notifyDiagnoseBanTitle", "notify.diagnoseBan.title", "Teşhis: ban bulundu", "Diagnosis: ban found"),
    ("banMatrixRecent", "banMatrix.recent", "Son 7 gün", "Last 7 days"),
    ("banMatrixRecentValue", "banMatrix.recentValue", "%@ · %@", "%@ · %@"),
    ("diagnoseRangeBanExplanation", "diagnose.rangeBan.explanation", "Ban tek bir IP'ye değil, IP aralığınıza (/24 veya /16) uygulanıyor; IP'nizi yenilemek sizi aynı aralıkta tutar, bu yüzden yetmez.", "The ban covers your IP range (/24 or /16), not a single IP; renewing your IP keeps you in the same range, so it is not enough."),
    ("diagnoseRangeBanRange", "diagnose.rangeBan.range", "Engellenen aralık: %@", "Blocked range: %@"),
    ("diagnoseRangeBanHintTitle", "diagnose.rangeBan.hintTitle", "Ağı değiştir", "Change network"),
    ("diagnoseRangeBanHint", "diagnose.rangeBan.hint", "Mobil hotspot'a geçin ya da çıkışı farklı bir aralıkta olan bir VPN kullanın, sonra teşhisi yeniden çalıştırın.", "Switch to a mobile hotspot or a VPN whose exit is in a different range, then run the diagnosis again."),
    ("notifyRangeBanTitle", "notify.rangeBan.title", "Aralık banı algılandı — ağı değiştirin", "Range ban detected — change your network"),
    ("diagnoseReportHistory", "diagnose.report.history", "Geçmiş (son 10 çalışma)", "History (last 10 runs)"),
    ("diagnoseColumnTime", "diagnose.column.time", "Zaman", "Time"),
    ("intentDiagnoseTitle", "intent.diagnose.title", "Sunucuyu teşhis et", "Diagnose Server"),
    ("intentCopyReportTitle", "intent.copyReport.title", "Teşhis raporunu kopyala", "Copy Diagnosis Report"),
    ("intentDiagnoseShort", "intent.short.diagnose", "Bağlantı teşhisi", "Diagnose Connection"),
    ("intentCopyReportShort", "intent.short.copyReport", "Teşhis raporu", "Diagnosis Report"),
    ("intentParameterMasked", "intent.parameter.masked", "Maskeli (CID ve IP gizli)", "Masked (CID and IP hidden)"),
    ("intentDialogDiagnose", "intent.dialog.diagnose", "%@: %@", "%@: %@"),
    ("intentDialogCopyReport", "intent.dialog.copyReport", "%@ için teşhis raporu panoya kopyalandı.", "The diagnosis report for %@ was copied to the clipboard."),
    ("intentErrorNoDiagnosis", "intent.error.noDiagnosis", "Bu oturumda bu sunucu için teşhis yok; önce “Sunucuyu teşhis et” kısayolunu çalıştırın.", "There is no diagnosis of this server in this session; run “Diagnose Server” first."),
    ("intentErrorNoNetwork", "intent.error.noNetwork", "Ağ bağlantısı yok; teşhis yapılamadı.", "No network connection; the diagnosis could not run."),
    ("intentErrorClipboard", "intent.error.clipboard", "Panoya kopyalanamadı.", "Could not copy to the clipboard."),
    ("diagnoseCondebugAction", "diagnose.condebug.action", "Oyunu günlükle başlat", "Launch Game with Logging"),
    ("diagnoseCondebugHelp", "diagnose.condebug.help", "Xash3D'yi -condebug ile açar; motor qconsole.log günlüğünü yazar. Oyun dosyalarına dokunulmaz.", "Opens Xash3D with -condebug so the engine writes qconsole.log. No game file is changed."),
    ("diagnoseCondebugGameRunning", "diagnose.condebug.gameRunning", "Oyun açık; günlükle başlatmak için önce oyunu kapatın.", "The game is running; quit it first to launch it with logging."),
    ("diagnoseCondebugAppMissing", "diagnose.condebug.appMissing", "Xash3D-FWGS.app bulunamadı (/Applications).", "Xash3D-FWGS.app was not found (/Applications)."),
    ("diagnoseCondebugWaiting", "diagnose.condebug.waiting", "Oyun başlatıldı; günlük bekleniyor…", "Game launched; waiting for the log…"),
    ("diagnoseCondebugActive", "diagnose.condebug.active", "Günlük etkin: %@", "Logging is on: %@"),
    ("diagnoseCondebugNoLog", "diagnose.condebug.noLog", "10 sn içinde günlük oluşmadı. Beklenen dosya: %@", "No log appeared within 10 seconds. Expected file: %@"),
    ("diagnoseCondebugFailed", "diagnose.condebug.failed", "Oyun başlatılamadı: %@", "The game could not be launched: %@"),
    ("launchSummaryTitle", "launchSummary.title", "Açılış özeti", "Launch summary"),
    ("launchSummaryText", "launchSummary.text", "%@: son 7 günde %@ ban", "%@: %@ bans in the last 7 days"),
    ("launchSummaryDetails", "launchSummary.details", "Ayrıntılar", "Details"),
    ("launchSummaryDismiss", "launchSummary.dismiss", "Bugün gizle", "Hide for Today"),
    ("diagnoseStepRules", "diagnose.step.rules", "A2S_RULES (sunucu kuralları)", "A2S_RULES (server rules)"),
    ("diagnoseVerdictPasswordProtected", "diagnose.verdict.passwordProtected", "Sunucu şifreli: kurallar sv_password bildiriyor.", "The server is password protected: its rules report sv_password."),
    ("diagnoseAdvicePasswordProtected", "diagnose.advice.passwordProtected", "Şifreyi sunucu sahibinden isteyin.", "Ask the server owner for the password."),
    ("diagnoseShortPasswordProtected", "diagnose.short.passwordProtected", "Şifreli", "Password"),
    ("diagnosePasswordNote", "diagnose.passwordNote", "Sunucu şifreli (sv_password); şifreyi sunucu sahibinden isteyin.", "The server is password protected (sv_password); ask the server owner for the password."),
    ("serverDetailsSectionTitle", "serverDetails.title", "Sunucu ayrıntıları", "Server details"),
    ("serverDetailsIntro", "serverDetails.intro", "Oyuncular ve kurallar yalnız Yenile'ye bastığınızda sorgulanır; otomatik yenileme yok.", "Players and rules are queried only when you press Refresh; nothing refreshes automatically."),
    ("serverDetailsLoading", "serverDetails.loading", "Sunucu sorgulanıyor…", "Querying the server…"),
    ("serverDetailsUpdated", "serverDetails.updated", "Güncellendi: %@", "Updated: %@"),
    ("serverDetailsPlayers", "serverDetails.players", "Oyuncular (%@)", "Players (%@)"),
    ("serverDetailsPlayersEmpty", "serverDetails.players.empty", "Sunucuda oyuncu yok.", "No players on the server."),
    ("serverDetailsColumnName", "serverDetails.column.name", "Ad", "Name"),
    ("serverDetailsColumnScore", "serverDetails.column.score", "Skor", "Score"),
    ("serverDetailsColumnTime", "serverDetails.column.time", "Süre", "Time"),
    ("serverDetailsRules", "serverDetails.rules", "Kurallar (%@)", "Rules (%@)"),
    ("serverDetailsRulesEmpty", "serverDetails.rules.empty", "Sunucu kural bildirmedi.", "The server reported no rules."),
    ("serverDetailsRulesSearch", "serverDetails.rules.search", "Kurallarda ara", "Search rules"),
    ("serverDetailsRulesNoMatch", "serverDetails.rules.noMatch", "“%@” ile eşleşen kural yok.", "No rule matches “%@”."),
    ("serverDetailsRulesMore", "serverDetails.rules.more", "%@ / %@ kural gösteriliyor; diğerleri için arayın.", "Showing %@ of %@ rules; search to find the rest."),
    ("serverDetailsHighlights", "serverDetails.highlights", "Öne çıkanlar", "Highlights"),
    ("serverDetailsPasswordOn", "serverDetails.password.on", "Şifreli", "Password protected"),
    ("serverDetailsPasswordOff", "serverDetails.password.off", "Şifresiz", "No password"),
    ("serverDetailsTruncated", "serverDetails.truncated", "Yanıt 4096 baytı aştı veya eksik geldi; liste kısaltıldı.", "The reply was over 4096 bytes or incomplete; the list is cut short."),
    ("serverDetailsErrorNoChallenge", "serverDetails.error.noChallenge", "Sunucu challenge isteğine (W) yanıt vermedi.", "The server did not answer the challenge request (W)."),
    ("serverDetailsErrorNoReply", "serverDetails.error.noReply", "Sunucu yanıt vermedi.", "The server did not answer."),
    ("serverDetailsErrorMalformed", "serverDetails.error.malformed", "Sunucu okunamayan bir yanıt gönderdi.", "The server sent an unreadable reply."),
    ("serverDetailsErrorUnreachable", "serverDetails.error.unreachable", "Sunucu adresi kullanılamıyor; adresi ve ağı kontrol edin.", "The server address can't be used; check the address and the network."),
    ("banRecordTitle", "banRecord.title", "Ban kaydı", "Ban record"),
    ("banRecordSettings", "banRecord.settings", "Ban kaydı (JSON uç noktası)", "Ban record (JSON endpoint)"),
    ("banRecordEnabled", "banRecord.enabled", "Teşhiste ban kaydını sorgula", "Look up the ban record when diagnosing"),
    ("banRecordField", "banRecord.field", "JSON URL şablonu ({cid}, {ip})", "JSON URL template ({cid}, {ip})"),
    ("banRecordToken", "banRecord.token", "Bearer token (isteğe bağlı)", "Bearer token (optional)"),
    ("banRecordTokenNote", "banRecord.tokenNote", "Token yalnız Anahtar Zinciri'nde saklanır; rapora ve yedeğe yazılmaz.", "The token is kept only in the Keychain; it is never written to reports or backups."),
    ("banRecordTokenStored", "banRecord.tokenStored", "Anahtar Zinciri'nde bir token kayıtlı.", "A token is stored in the Keychain."),
    ("banRecordTokenRemove", "banRecord.tokenRemove", "Token'ı sil", "Remove Token"),
    ("banRecordSaved", "banRecord.saved", "Ban kaydı ayarları kaydedildi.", "Ban record settings saved."),
    ("banRecordCheck", "banRecord.check", "Ban kaydını kontrol et", "Check Ban Record"),
    ("banRecordLoading", "banRecord.loading", "Ban kaydı sorgulanıyor…", "Looking up the ban record…"),
    ("banRecordNone", "banRecord.none", "Kayıtta etkin ban yok.", "No active ban in the record."),
    ("banRecordActive", "banRecord.active", "Etkin ban: %@", "Active bans: %@"),
    ("banRecordReason", "banRecord.reason", "Sebep: %@", "Reason: %@"),
    ("banRecordAdmin", "banRecord.admin", "Admin: %@", "Admin: %@"),
    ("banRecordCreated", "banRecord.created", "Başlangıç: %@", "Banned on: %@"),
    ("banRecordRemaining", "banRecord.remaining", "Kalan süre: %@", "Time left: %@"),
    ("banRecordPermanent", "banRecord.permanent", "Kalıcı ban", "Permanent ban"),
    ("banRecordErrorUnauthorized", "banRecord.error.unauthorized", "Ban kaydı erişimi reddetti (HTTP %@); token'ı kontrol edin.", "The ban record refused access (HTTP %@); check the token."),
    ("banRecordErrorNotFound", "banRecord.error.notFound", "Ban kaydı adresi bulunamadı (HTTP 404).", "The ban record address was not found (HTTP 404)."),
    ("banRecordErrorHttp", "banRecord.error.http", "Ban kaydı HTTP %@ ile yanıt verdi.", "The ban record answered with HTTP %@."),
    ("banRecordErrorTimeout", "banRecord.error.timeout", "Ban kaydı 10 saniye içinde yanıt vermedi.", "The ban record did not answer within 10 seconds."),
    ("banRecordErrorNetwork", "banRecord.error.network", "Ban kaydına ulaşılamadı.", "The ban record could not be reached."),
    ("banRecordErrorJson", "banRecord.error.json", "Ban kaydı yanıtı okunabilir JSON değil.", "The ban record reply is not readable JSON."),
    ("banRecordErrorKeychain", "banRecord.error.keychain", "Token Anahtar Zinciri'nden okunamadı.", "The token could not be read from the Keychain."),
    ("banRecordFallback", "banRecord.fallback", "Ban listesi sayfasını yine de açabilirsiniz.", "You can still open the ban list page."),
    ("banRecordReport", "banRecord.report", "Ban kaydı: %@ etkin", "Ban record: %@ active"),
    ("banRecordReportUnavailable", "banRecord.reportUnavailable", "Ban kaydı: alınamadı", "Ban record: unavailable"),
    ("appealBanRecord", "appeal.banRecord", "Ban kaydı: %@", "Ban record: %@"),
    ("vpnCardCidTitle", "vpn.card.cid.title", "VPN değiştirmek CID banını çözmez", "Changing the VPN does not lift a CID ban"),
    ("vpnCardCidText", "vpn.card.cid.text", "CID istemci IP'nizden değil, sunucu adresinden (ve kimlik dosyanızdan) türetilir. VPN veya çıkış değişimi yalnız IP banında işe yarar.", "The CID is derived from the server address (and your identity file), not from your IP. A VPN or another exit only helps against an IP ban."),
    ("vpnCardIpTitle", "vpn.card.ip.title", "VPN çıkışını değiştirmek yardımcı olabilir", "Changing the VPN exit may help"),
    ("vpnCardIpText", "vpn.card.ip.text", "Bu bir IP banı: sunucunun banlamadığı bir VPN çıkışı bağlanmanızı sağlayabilir. Kalıcı çözüm için unban mesajını da gönderin.", "This is an IP ban: a VPN exit the server has not banned can let you in. Send the unban message for a lasting fix."),
    ("vpnHelpTitle", "vpn.help.title", "VPN ve banlar", "VPN and bans"),
    ("vpnHelpText", "vpn.help.text", "IP banı genel IP'nize bağlıdır; başka bir ağ veya VPN çıkışı onu aşar. Aralık banı /24 veya /16 bloğunu kapatır; başka bir aralıktan çıkış gerekir. CID banı bu sunucu için kimliğinize bağlıdır; VPN onu değiştirmez, yöneticiden unban isteyin.", "An IP ban is tied to your public IP; another network or VPN exit avoids it. A range ban blocks the whole /24 or /16; you need an exit in another range. A CID ban is tied to your identity for this server; a VPN does not change it, so ask the admin for an unban."),
    ("banExpiryNotifyToggle", "banExpiry.notifyToggle", "Bitişte bildir", "Notify When It Ends"),
    ("banExpiryScheduled", "banExpiry.scheduled", "Planlanan bildirim: %@", "Scheduled notification: %@"),
    ("banExpirySoonTitle", "banExpiry.soonTitle", "Ban 10 dakika içinde kalkıyor", "Ban lifts in 10 minutes"),
    ("banExpiryEndedTitle", "banExpiry.endedTitle", "Ban kalktı", "Ban lifted"),
    ("banExpirySoonBody", "banExpiry.soonBody", "%@: ban %@ itibarıyla bitiyor", "%@: the ban ends at %@"),
    ("banExpiryEndedBody", "banExpiry.endedBody", "%@: süreli ban sona erdi", "%@: the timed ban has ended"),
    ("banExpiryUpcomingTitle", "banExpiry.upcomingTitle", "Yaklaşan ban bitişleri", "Upcoming ban expiries"),
    ("banExpiryUpcomingLine", "banExpiry.upcomingLine", "%@: %@ sonra (%@)", "%@: in %@ (%@)"),
    ("banExpirySoonSetting", "banExpiry.soonSetting", "Ban bitişinden 10 dakika önce de bildir", "Also notify 10 minutes before a ban ends"),
    ("banExpiryLimitNote", "banExpiry.limitNote", "Ban bitişi yalnız uygulama açıkken bildirilir; uygulama kapalıyken bildirim kurulmaz.", "Ban expiries are notified only while the app is running; nothing is scheduled while it is closed."),
    ("widgetDisplayName", "widget.displayName", "Oyuncu Kimliği", "Player Identity"),
    ("widgetDescription", "widget.description", "Genel durum, kısa CID ve ilk sunucuların ban durumu.", "Overall status, short CID and the ban status of your first servers."),
    ("widgetOpenApp", "widget.openApp", "Uygulamayı açın", "Open the app"),
    ("widgetNoServers", "widget.noServers", "Sunucu yok", "No servers"),
    ("serverBrowserTitle", "serverBrowser.title", "Sunucu bul", "Find Servers"),
    ("serverBrowserHelp", "serverBrowser.help", "Sunucu bul (⌘B)", "Find Servers (⌘B)"),
    ("serverBrowserSearch", "serverBrowser.search", "Sunucuları ara", "Search Servers"),
    ("serverBrowserReload", "serverBrowser.reload", "Listeyi yenile", "Reload List"),
    ("serverBrowserProgressMaster", "serverBrowser.progress.master", "Ana sunucu soruluyor… %@ adres", "Asking the master server… %@ addresses"),
    ("serverBrowserProgressServers", "serverBrowser.progress.servers", "%@ / %@ sunucu soruldu · %@ yanıt", "%@ of %@ servers asked · %@ replied"),
    ("serverBrowserFilterMap", "serverBrowser.filter.map", "Harita", "Map"),
    ("serverBrowserFilterName", "serverBrowser.filter.name", "İsim", "Name"),
    ("serverBrowserFilterMinPlayers", "serverBrowser.filter.minPlayers", "En az oyuncu", "Min. players"),
    ("serverBrowserFilterNotEmpty", "serverBrowser.filter.notEmpty", "Boş olmayan", "Not empty"),
    ("serverBrowserFilterNoPassword", "serverBrowser.filter.noPassword", "Şifresiz", "No password"),
    ("serverBrowserFilterMaxPing", "serverBrowser.filter.maxPing", "En fazla ping (ms)", "Max. ping (ms)"),
    ("serverBrowserFilterClear", "serverBrowser.filter.clear", "Filtreleri temizle", "Clear Filters"),
    ("serverBrowserSort", "serverBrowser.sort", "Sırala", "Sort"),
    ("serverBrowserSortPlayers", "serverBrowser.sort.players", "Oyuncu", "Players"),
    ("serverBrowserSortPing", "serverBrowser.sort.ping", "Ping", "Ping"),
    ("serverBrowserColumnPassword", "serverBrowser.column.password", "Şifre", "Password"),
    ("serverBrowserPasswordOn", "serverBrowser.password.on", "Şifreli", "Password protected"),
    ("serverBrowserPasswordUnknown", "serverBrowser.password.unknown", "Şifre durumu bilinmiyor", "Password status unknown"),
    ("serverBrowserAdded", "serverBrowser.added", "Eklendi", "Added"),
    ("serverBrowserCount", "serverBrowser.count", "%@ / %@ sunucu gösteriliyor", "Showing %@ of %@ servers"),
    ("serverBrowserMore", "serverBrowser.more", "İlk %@ satır gösteriliyor; filtreyi daraltın.", "Showing the first %@ rows; narrow the filter."),
    ("serverBrowserIncompleteNote", "serverBrowser.incompleteNote", "Ana sunucu listesi zaman zaman eksik olabilir.", "The master server list may be incomplete at times."),
    ("serverBrowserCacheNote", "serverBrowser.cacheNote", "Ana sunucuya ulaşılamadı; %@ tarihli önbellekteki adresler kullanıldı.", "The master server could not be reached; using the cached addresses from %@."),
    ("serverBrowserPartialNote", "serverBrowser.partialNote", "Arama süre veya adres sınırında durdu; liste kısmi.", "The search stopped at the time or address limit; the list is partial."),
    ("serverBrowserEmptyTitle", "serverBrowser.empty.title", "Sunucu bulunamadı", "No servers found"),
    ("serverBrowserEmptyBody", "serverBrowser.empty.body", "Ana sunucu adres döndürmedi ya da hiçbir sunucu yanıt vermedi.", "The master server returned no addresses, or no server replied."),
    ("serverBrowserNoMatchTitle", "serverBrowser.noMatch.title", "Filtreye uyan sunucu yok", "No servers match the filter"),
    ("serverBrowserNoMatchBody", "serverBrowser.noMatch.body", "Filtreleri gevşetin ya da temizleyin.", "Loosen or clear the filters."),
    ("serverBrowserErrorTitle", "serverBrowser.error.title", "Liste alınamadı", "Could not get the server list"),
    ("serverBrowserErrorDns", "serverBrowser.error.dns", "Ana sunucunun adı çözülemedi (DNS). İnternet bağlantınızı denetleyip tekrar deneyin.", "The master server's name could not be resolved (DNS). Check your internet connection and try again."),
    ("serverBrowserErrorNetwork", "serverBrowser.error.network", "Ana sunucuya istek gönderilemedi (ağ hatası). Tekrar deneyin.", "The request to the master server could not be sent (network error). Try again."),
    ("serverBrowserErrorTimeout", "serverBrowser.error.timeout", "Ana sunucu zamanında yanıt vermedi. Tekrar deneyin.", "The master server did not reply in time. Try again."),
    ("serverBrowserCancelled", "serverBrowser.cancelled", "Arama iptal edildi.", "The search was cancelled."),
    ("serverBrowserIdle", "serverBrowser.idle", "Çevrimiçi GoldSrc sunucularını listelemek için aramayı başlatın.", "Start a search to list the online GoldSrc servers."),
    ("serverBrowserRowGone", "serverBrowser.rowGone", "%@ yanıt vermedi; listeden çıkarıldı.", "%@ did not reply and was removed from the list."),
    ("serverBrowserA11yRow", "serverBrowser.a11y.row", "%@, harita %@, %@ oyuncu, ping %@ ms", "%@, map %@, %@ players, ping %@ ms"),
    ("serverBrowserA11yTable", "serverBrowser.a11y.table", "Sunucu listesi", "Server list"),
    ("syncFolderTitle", "sync.folder.title", "Senkron klasörü", "Sync Folder"),
    ("syncFolderCaption", "sync.folder.caption", "Profiller, sunucular, izlenen sunucular, notlar ve tercihler seçtiğiniz klasördeki (iCloud Drive, ağ diski, USB) playeridentity-sync.json dosyasıyla eşitlenir.", "Profiles, servers, watched servers, notes and preferences are synced through playeridentity-sync.json in a folder you choose (iCloud Drive, a network disk, USB)."),
    ("syncFolderNone", "sync.folder.none", "Klasör seçilmedi", "No folder selected"),
    ("syncChoose", "sync.choose", "Klasör Seç…", "Choose Folder…"),
    ("syncRemove", "sync.remove", "Kaldır", "Remove"),
    ("syncRemoveHint", "sync.remove.hint", "Klasör kaldırılınca yerel veriler korunur; klasördeki dosya silinmez.", "Removing the folder keeps the local data; the file in the folder is not deleted."),
    ("syncNow", "sync.now", "Şimdi Senkronla", "Sync Now"),
    ("syncRunning", "sync.running", "Senkronlanıyor…", "Syncing…"),
    ("syncNever", "sync.never", "Henüz senkronlanmadı.", "Not synced yet."),
    ("syncLast", "sync.last", "Son senkron: %@", "Last sync: %@"),
    ("syncConflicts", "sync.conflicts", "Çakışma: %@ (yerel sürüm korundu)", "Conflicts: %@ (the local version was kept)"),
    ("syncUnencrypted", "sync.unencrypted", "Senkron dosyası şifrelenmemiş düz JSON'dur; klasöre erişen herkes okuyabilir. Ban listesi token'ları, RCON parolası, CID'ler, teşhis geçmişi ve metrikler dosyaya hiç yazılmaz.", "The sync file is unencrypted plain JSON: anyone with access to the folder can read it. Ban list tokens, RCON passwords, CIDs, diagnosis history and metrics are never written to it."),
    ("syncPanelMessage", "sync.panel.message", "Senkron dosyasının tutulacağı klasörü seçin.", "Choose the folder that keeps the sync file."),
    ("syncPanelPrompt", "sync.panel.prompt", "Seç", "Choose"),
    ("syncErrorFolderMissing", "sync.error.folderMissing", "Senkron klasörü bulunamadı. Senkron durdu; yerel veriler değişmedi.", "The sync folder cannot be found. Sync stopped; local data is unchanged."),
    ("syncErrorFolderAccess", "sync.error.folderAccess", "Senkron klasörüne erişilemiyor (%@). Senkron durdu; yerel veriler değişmedi.", "The sync folder cannot be accessed (%@). Sync stopped; local data is unchanged."),
    ("syncErrorCorrupt", "sync.error.corrupt", "Senkron dosyası bozuk; %@ olarak yedeklendi. Senkron durdu; yerel veriler değişmedi.", "The sync file is damaged; it was kept as %@. Sync stopped; local data is unchanged."),
    ("syncErrorUnsupported", "sync.error.unsupported", "Senkron dosyası daha yeni bir sürümle yazılmış (şema %@). Senkron durdu; dosyaya dokunulmadı.", "The sync file was written by a newer version (schema %@). Sync stopped; the file was not changed."),
    ("syncErrorLocalRecord", "sync.error.localRecord", "Yerel kayıt okunamadığı için senkron durdu.", "Sync stopped because the local record cannot be read."),
    ("rconTitle", "rcon.title", "Sunucu konsolu (salt okunur)", "Server Console (read-only)"),
    ("rconCaption", "rcon.caption", "Sunucunun oyuncu ve ban listelerini RCON ile okur. Yalnız sabit okuma komutları gönderilir; ban ekleme veya değişiklik yapılamaz.", "Reads the server's player and ban lists over RCON. Only fixed read commands are sent; nothing can be banned or changed."),
    ("rconEnabled", "rcon.enabled", "RCON'u etkinleştir", "Enable RCON"),
    ("rconPort", "rcon.port", "RCON portu", "RCON port"),
    ("rconPortInvalid", "rcon.port.invalid", "Port 1 ile 65535 arasında olmalı.", "The port must be between 1 and 65535."),
    ("rconUnencrypted", "rcon.unencrypted", "RCON düz UDP'dir: şifreleme yoktur, parola ağda açık gider.", "RCON is plain UDP: there is no encryption and the password travels over the network in the clear."),
    ("rconPasswordSet", "rcon.password.set", "Parolayı ayarla", "Set Password"),
    ("rconPasswordField", "rcon.password.field", "RCON parolası", "RCON password"),
    ("rconPasswordNote", "rcon.password.note", "Yalnız macOS Keychain'de saklanır; dosyalara, raporlara ve loglara asla yazılmaz.", "Stored only in the macOS Keychain; never written to files, reports or logs."),
    ("rconPasswordStored", "rcon.password.stored", "Parola Keychain'de kayıtlı.", "Password stored in the Keychain."),
    ("rconPasswordSaved", "rcon.password.saved", "Parola Keychain'e kaydedildi.", "Password saved to the Keychain."),
    ("rconPasswordMissing", "rcon.password.missing", "Parola ayarlanmadı: komutlar kullanılamaz.", "No password set: the commands are unavailable."),
    ("rconPasswordRemove", "rcon.password.remove", "Parolayı kaldır", "Remove Password"),
    ("rconCommandStatus", "rcon.command.status", "Status", "Status"),
    ("rconCommandBanlist", "rcon.command.banlist", "Ban listesi", "Ban List"),
    ("rconCommandListip", "rcon.command.listip", "IP listesi", "IP List"),
    ("rconCommandStats", "rcon.command.stats", "İstatistik", "Stats"),
    ("rconCommandUsers", "rcon.command.users", "Kullanıcılar", "Users"),
    ("rconRunning", "rcon.running", "%@ çalışıyor…", "Running %@…"),
    ("rconOutput", "rcon.output", "Çıktı: %@", "Output: %@"),
    ("rconOutputEmpty", "rcon.output.empty", "Henüz çıktı yok. Bir komut seçin.", "No output yet. Pick a command."),
    ("rconOutputRaw", "rcon.output.raw", "Ham çıktı (ayrıştırılamadı)", "Raw output (not parsed)"),
    ("rconOutputTruncated", "rcon.output.truncated", "Çıktı 64 KB'de kesildi.", "The output was cut at 64 KB."),
    ("rconPlayers", "rcon.players", "Oyuncular: %@", "Players: %@"),
    ("rconPlayersEmpty", "rcon.players.empty", "Sunucuda oyuncu yok.", "No players on the server."),
    ("rconIps", "rcon.ips", "Filtrelenen IP adresleri: %@", "Filtered IP addresses: %@"),
    ("rconIpsEmpty", "rcon.ips.empty", "IP filtre listesi boş.", "The IP filter list is empty."),
    ("rconBans", "rcon.bans", "Ban listesi: %@ satır", "Ban list: %@ lines"),
    ("rconBansMore", "rcon.bans.more", "İlk %@ satır gösteriliyor.", "Showing the first %@ lines."),
    ("rconErrorAuth", "rcon.error.auth", "Kimlik doğrulama başarısız: RCON parolası yanlış.", "Authentication failed: the RCON password is wrong."),
    ("rconErrorTimeout", "rcon.error.timeout", "Yanıt yok (zaman aşımı). Sunucu kapalı ya da RCON portu yanlış olabilir.", "No reply (timed out). The server may be offline or the RCON port may be wrong."),
    ("rconErrorClosed", "rcon.error.closed", "Sunucu bu portta RCON kabul etmiyor (RCON kapalı).", "The server does not accept RCON on this port (RCON is off)."),
    ("rconErrorUnreachable", "rcon.error.unreachable", "Sunucu adresi RCON için kullanılamıyor.", "The server address cannot be used for RCON."),
    ("rconErrorRejected", "rcon.error.rejected", "Sunucu hata bildirdi; ham çıktısı gösteriliyor.", "The server reported an error; its raw output is shown."),
    ("rconErrorUnknownCommand", "rcon.error.unknownCommand", "Sunucu bu komutu tanımıyor; ham çıktısı gösteriliyor.", "The server does not know this command; its raw output is shown."),
    ("rconErrorKeychain", "rcon.error.keychain", "Keychain okunamadı veya yazılamadı.", "The Keychain could not be read or written."),
    ("rconErrorDisabled", "rcon.error.disabled", "Önce bu sunucu için RCON'u açın.", "Turn on RCON for this server first."),
    ("rconErrorNotAllowed", "rcon.error.notAllowed", "Yalnız beyaz listedeki okuma komutları gönderilebilir.", "Only the read commands of the allowlist can be sent."),
    ("rconA11yOutput", "rcon.a11y.output", "Konsol çıktısı", "Console output"),
    ("macIdentityTitle", "macIdentity.title", "macOS donanım kimliği", "macOS Hardware Identity"),
    ("macIdentityStateSupported", "macIdentity.state.supported", "Göstergeler bulundu", "Indicators found"),
    ("macIdentityStateUnsupported", "macIdentity.state.unsupported", "Desteklenmiyor", "Not supported"),
    ("macIdentityStateUnknown", "macIdentity.state.unknown", "Belirsiz", "Uncertain"),
    ("macIdentityStateChecking", "macIdentity.state.checking", "Kontrol ediliyor…", "Checking…"),
    ("macIdentityTextHealthy", "macIdentity.text.healthy", "Sıfır olmayan kimlik ve donanım-kimliği statik göstergeleri bulundu. Tekillik doğrudan doğrulanmadı.", "A non-zero identity and static hardware-identity indicators were found. Uniqueness was not directly verified."),
    ("macIdentityTextNonzeroWithoutEvidence", "macIdentity.text.nonzeroWithoutEvidence", "Kimlik dolu (sıfır değil), ancak bu motorda statik donanım-kimliği doğrulaması yapılamadı. Uyumlu motor önerilir.", "The identity is set (not zero), but static hardware-identity verification was not possible for this engine. A compatible engine is recommended."),
    ("macIdentityTextZero", "macIdentity.text.zero", "Kimlik henüz oluşmadı veya sıfır. Motoru açıp kapatarak yeniden oluşturabilirsiniz.", "The identity has not been created yet or is zero. You can recreate it by opening and quitting the engine."),
    ("macIdentityTextUnsupported", "macIdentity.text.unsupported", "Kurulu motor macOS donanım kimliğini desteklemiyor. Uyumlu bir sürüm gerekli.", "The installed engine does not support the macOS hardware identity. A compatible version is required."),
    ("macIdentityTextEngineNotFound", "macIdentity.text.engineNotFound", "Motor bulunamadı. Motor yolunu kontrol edin.", "Engine not found. Check the engine path."),
    ("macIdentityTextEngineUnverifiable", "macIdentity.text.engineUnverifiable", "Motor paketi doğrulanamadı. Motor yolunu ve dosya izinlerini kontrol edin.", "The engine package could not be verified. Check the engine path and its file permissions."),
    ("macIdentityTextIdentityUnreadable", "macIdentity.text.identityUnreadable", "Kimlik dosyası erişilemiyor (izin, G/Ç veya biçim hatası). Dosya izinlerini kontrol edip Yenile'ye basın.", "The identity file cannot be accessed (permission, I/O or format error). Check the file permissions and press Refresh."),
    ("macIdentityTextEngineRunning", "macIdentity.text.engineRunning", "Motor açık; motor taranmadı ve kimlik okunmadı. Motoru kapatıp Yenile'ye basın.", "The engine is running, so it was not scanned and the identity was not read. Quit the engine, then press Refresh."),
    ("macIdentityZeroShared", "macIdentity.zeroShared", "Ham kimlik sıfır: kimliği sıfır olan tüm Mac'ler her sunucuda aynı CID'yi paylaşır.", "The raw identity is zero: every Mac with a zero identity shares the same CID on each server."),
    ("macIdentityRotationNote", "macIdentity.rotationNote", "Rastgele kimlik değişimi yoktur: kimlik bu Mac'in donanımından türetilir; dosya silinse bile aynı Mac'te aynı kimlik yeniden oluşur.", "There is no random identity change: the identity comes from this Mac's hardware, so the same Mac recreates the same identity even if the file is deleted."),
    ("macIdentityDiagnosticHint", "macIdentity.diagnosticHint", "Ayrıntı için Yenile'ye basın veya Terminal'de çalıştırın: playeridentityctl diagnose --macos-identity", "For details press Refresh or run in Terminal: playeridentityctl diagnose --macos-identity"),
    ("macIdentityCidMasked", "macIdentity.cidMasked", "Yerel CID (maskeli): %@", "Local CID (masked): %@"),
    ("macIdentityEvidence", "macIdentity.evidence", "Statik kanıt: %@/4", "Static evidence: %@/4"),
    ("macIdentityEngine", "macIdentity.engine", "Motor: %@", "Engine: %@"),
    ("macIdentityActionDownload", "macIdentity.action.download", "Uyumlu motoru indir", "Download Compatible Engine"),
    ("macIdentityActionDownloadHint", "macIdentity.action.downloadHint", "Resmi sürüm sayfasını varsayılan tarayıcıda açar; uygulama hiçbir şey indirmez veya değiştirmez.", "Opens the official release page in your default browser; the app downloads and changes nothing."),
    ("macIdentityActionDownloadFailed", "macIdentity.action.downloadFailed", "Sürüm sayfası açılamadı.", "The release page could not be opened."),
    ("macIdentityActionRegenerate", "macIdentity.action.regenerate", "Kimliği yeniden oluştur", "Regenerate Identity"),
    ("macIdentityActionRegenerateHint", "macIdentity.action.regenerateHint", "Motoru açar; motor kimliği bu Mac'in donanım kimliğiyle kendisi oluşturur. Uygulama kimlik dosyasına yazmaz ve dosyayı silmez.", "Opens the engine, which creates the identity from this Mac's hardware itself. The app neither writes nor deletes the identity file."),
    ("macIdentityRegenerateCloseEngine", "macIdentity.regenerate.closeEngine", "Önce motoru kapatın.", "Quit the engine first."),
    ("macIdentityRegenerateConfirmTitle", "macIdentity.regenerate.confirmTitle", "Motor açılsın mı?", "Open the engine?"),
    ("macIdentityRegenerateConfirmMessage", "macIdentity.regenerate.confirmMessage", "Motor açılacak ve kimliği bu Mac'in donanım kimliğiyle oluşturacak. Ana menü göründüğünde motoru kapatın, sonra Yenile'ye basın.", "The engine will open and create the identity from this Mac's hardware. When the main menu appears, quit the engine, then press Refresh."),
    ("macIdentityRegenerateConfirmAction", "macIdentity.regenerate.confirmAction", "Motoru Aç", "Open Engine"),
    ("macIdentityRegenerateLaunched", "macIdentity.regenerate.launched", "Motor açıldı. Motoru kapatın, sonra Yenile'ye basın.", "The engine was opened. Quit it, then press Refresh."),
    ("macIdentityRegenerateFailed", "macIdentity.regenerate.failed", "Motor açılamadı: %@", "The engine could not be opened: %@"),
    ("macIdentityRegenerateUnavailable", "macIdentity.regenerate.unavailable", "Motor bu yolda artık kullanılamıyor. Yenile'ye basın.", "The engine is no longer available at this path. Press Refresh."),
    ("macIdentityRegenerateNotOffered", "macIdentity.regenerate.notOffered", "Bu durumda kimlik yeniden oluşturulamaz. Yenile'ye basın.", "The identity cannot be regenerated in this state. Press Refresh."),
    ("macIdentityA11yStatus", "macIdentity.a11y.status", "macOS donanım kimliği durumu: %@", "macOS hardware identity status: %@"),
    ("macIdentitySettingsTitle", "macIdentity.settings.title", "Motor uygulaması", "Engine app"),
    ("macIdentitySettingsCaption", "macIdentity.settings.caption", "macOS kimlik kontrolünün incelediği Xash3D uygulaması. Varsayılan: %@", "The Xash3D app the macOS identity check inspects. Default: %@"),
    ("macIdentitySettingsReset", "macIdentity.settings.reset", "Varsayılanı Kullan", "Use Default"),
    ("macIdentitySettingsPanelMessage", "macIdentity.settings.panelMessage", "Xash3D uygulamasını (.app) seçin.", "Choose the Xash3D app (.app)."),
    ("macIdentityOverrideRejected", "macIdentity.override.rejected", "Seçilen yol reddedildi (%@); varsayılan kullanılıyor.", "The chosen path was rejected (%@); the default is used."),
    ("macIdentityOverrideNotFound", "macIdentity.override.notFound", "bulunamadı", "not found"),
    ("macIdentityOverrideNotAppBundle", "macIdentity.override.notAppBundle", "bir .app paketi değil", "not an .app bundle"),
    ("macIdentityOverrideSymbolicLink", "macIdentity.override.symbolicLink", "sembolik bağlantı içeriyor", "contains a symbolic link"),
    ("macIdentityOverrideMissingExecutable", "macIdentity.override.missingExecutable", "Contents/MacOS içinde çalıştırılabilir dosya yok", "no executable in Contents/MacOS"),
    ("macIdentityOverrideInsideDataFolder", "macIdentity.override.insideDataFolder", "oyun verisi veya kimlik klasörü içinde", "inside the game data or identity folder"),
    ("macIdentityTextProcessUnavailable", "macIdentity.text.processUnavailable", "Motor süreç durumu doğrulanamadı; motor taranmadı ve kimlik okunmadı. Yeniden oluşturma engellendi. Tekrar denemek için Yenile'ye basın.", "The engine process state could not be verified, so the engine was not scanned and the identity was not read. Regeneration is blocked. Press Refresh to try again."),
    ("macIdentityOverrideUnreadable", "macIdentity.override.unreadable", "okunamıyor (izin veya G/Ç hatası)", "cannot be read (permission or I/O error)"),
    ("engineInstallActionInstall", "engineInstall.action.install", "Uyumlu motoru kur", "Install Compatible Engine"),
    ("engineInstallActionInstallHint", "engineInstall.action.installHint", "Resmi Xash3D-FWGS sürümünü indirir, SHA-256 ile doğrular, mevcut motoru yedekler ve değiştirir. Önce sürüm bilgisi gösterilir ve onayınız istenir.", "Downloads the official Xash3D-FWGS build, verifies its SHA-256, backs up the current engine and replaces it. The release details are shown first and your confirmation is required."),
    ("engineInstallActionReleasePage", "engineInstall.action.releasePage", "Resmi sürüm sayfası", "Official release page"),
    ("engineInstallBlockedRunning", "engineInstall.blocked.running", "Motor açık. Kurulum için önce motoru kapatın.", "The engine is running. Quit it before installing."),
    ("engineInstallBlockedUnavailable", "engineInstall.blocked.unavailable", "Motor süreç durumu doğrulanamadı; kurulum başlatılamaz. Yenile'ye basın.", "The engine process state could not be verified, so the install cannot start. Press Refresh."),
    ("engineInstallBlockedArchitecture", "engineInstall.blocked.architecture", "Intel (x86_64) Mac'lerde kurulum henüz kapalı; resmi sürüm sayfasını kullanın.", "Installing is not available on Intel (x86_64) Macs yet; use the official release page."),
    ("engineInstallBlockedBusy", "engineInstall.blocked.busy", "Bir motor kurulumu zaten sürüyor.", "An engine install is already running."),
    ("engineInstallFetching", "engineInstall.fetching", "Sürüm bilgisi alınıyor…", "Getting the release details…"),
    ("engineInstallConfirmTitle", "engineInstall.confirm.title", "Uyumlu motor kurulsun mu?", "Install the compatible engine?"),
    ("engineInstallConfirmSource", "engineInstall.confirm.source", "Kaynak: FWGS/xash3d-fwgs, continuous (ön sürüm; içerik değişebilir)", "Source: FWGS/xash3d-fwgs, continuous (prerelease; its content can change)"),
    ("engineInstallConfirmCommit", "engineInstall.confirm.commit", "Commit: %@", "Commit: %@"),
    ("engineInstallConfirmAsset", "engineInstall.confirm.asset", "Dosya: %1$@ (%2$@)", "Asset: %1$@ (%2$@)"),
    ("engineInstallConfirmEngine", "engineInstall.confirm.engine", "Değişecek motor: %@", "Engine to replace: %@"),
    ("engineInstallConfirmFiles", "engineInstall.confirm.files", "Değişecek dosyalar: motor uygulaması ve etkin oyun klasöründeki 2 oyun kütüphanesi (client, hl). Kimlik dosyaları değiştirilmez, yalnız yedeklenir.", "Files that change: the engine app and the 2 game libraries (client, hl) of the active game folder. Identity files are not changed, only backed up."),
    ("engineInstallConfirmBackup", "engineInstall.confirm.backup", "Yedek yeri: %@", "Backup location: %@"),
    ("engineInstallConfirmCid", "engineInstall.confirm.cid", "Mevcut CID (maskeli): %@", "Current CID (masked): %@"),
    ("engineInstallConfirmCidNone", "engineInstall.confirm.cidNone", "yok", "none"),
    ("engineInstallConfirmCidWarning", "engineInstall.confirm.cidWarning", "Bu güncelleme yeni bir kimlik (CID) oluşturabilir. Sunucudaki ban veya hesap kaydı yeni kimlikle eşleşmeyebilir.", "This update may create a new identity (CID). A ban or account record on a server may not match the new identity."),
    ("engineInstallConfirmAccept", "engineInstall.confirm.accept", "CID'nin değişebileceğini anladım", "I understand the CID may change"),
    ("engineInstallConfirmFirstLaunch", "engineInstall.confirm.firstLaunch", "Kurulumdan sonra motoru bir kez açmanız gerekir; uygulama motoru kendiliğinden açmaz.", "After the install you have to open the engine once; the app never opens it on its own."),
    ("engineInstallConfirmLicense", "engineInstall.confirm.license", "Xash3D-FWGS (GPL) — kaynak: %@", "Xash3D-FWGS (GPL) — source: %@"),
    ("engineInstallConfirmInstall", "engineInstall.confirm.install", "Kur", "Install"),
    ("engineInstallPhaseDownloading", "engineInstall.phase.downloading", "İndiriliyor: %1$@ / %2$@", "Downloading: %1$@ of %2$@"),
    ("engineInstallPhaseVerifyingDigest", "engineInstall.phase.verifyingDigest", "SHA-256 doğrulanıyor…", "Verifying the SHA-256…"),
    ("engineInstallPhaseExtracting", "engineInstall.phase.extracting", "Arşiv açılıyor…", "Extracting the archive…"),
    ("engineInstallPhaseVerifyingSignature", "engineInstall.phase.verifyingSignature", "İmza doğrulanıyor…", "Verifying the signature…"),
    ("engineInstallPhasePreflight", "engineInstall.phase.preflight", "Ön kontroller yapılıyor…", "Running the pre-flight checks…"),
    ("engineInstallPhaseBackingUp", "engineInstall.phase.backingUp", "Yedekleniyor…", "Backing up…"),
    ("engineInstallPhaseInstalling", "engineInstall.phase.installing", "Kuruluyor…", "Installing…"),
    ("engineInstallPhaseRollingBack", "engineInstall.phase.rollingBack", "Geri alınıyor…", "Rolling back…"),
    ("engineInstallProgressNoCancel", "engineInstall.progress.noCancel", "Bu aşamada iptal edilemez; kurulum güvenli biçimde tamamlanır veya geri alınır.", "This step cannot be cancelled; the install completes or is rolled back safely."),
    ("engineInstallProgressCancelling", "engineInstall.progress.cancelling", "İptal ediliyor…", "Cancelling…"),
    ("engineInstallA11yProgress", "engineInstall.a11y.progress", "Motor kurulumu: %@", "Engine install: %@"),
    ("engineInstallStateVerifying", "engineInstall.state.verifying", "Kuruldu, doğrulanıyor", "Installed, verifying"),
    ("engineInstallResultInstalled", "engineInstall.result.installed", "Kurulum tamam. Kimlik henüz doğrulanmadı.", "Install complete. The identity is not verified yet."),
    ("engineInstallResultInstructions", "engineInstall.result.instructions", "Motoru bir kez açın, ana menü göründüğünde kapatın, sonra Yenile'ye basın.", "Open the engine once, quit it when the main menu appears, then press Refresh."),
    ("engineInstallResultGatekeeper", "engineInstall.result.gatekeeper", "macOS motoru açmayı engellerse: Sistem Ayarları > Gizlilik ve Güvenlik > \"Yine de Aç\" (yalnız bu uygulama için), sonra motoru tekrar açın. Uygulama bu uyarıyı otomatik olarak aşmaz.", "If macOS blocks opening the engine: System Settings > Privacy & Security > \"Open Anyway\" (for this app only), then open the engine again. The app never bypasses this warning."),
    ("engineInstallResultRepaired", "engineInstall.result.repaired", "Kimlik doğrulandı: genel ve oyun klasörü kimliği sıfır değil ve aynı. Tekillik doğrulanmadı.", "Identity verified: the global and game folder identities are non-zero and the same. Uniqueness was not verified."),
    ("engineInstallResultAlreadyHealthy", "engineInstall.result.alreadyHealthy", "Kimlik kurulumdan önce de sağlıklıydı ve öyle kaldı. Tekillik doğrulanmadı.", "The identity was already healthy before the install and still is. Uniqueness was not verified."),
    ("engineInstallResultNotVerified", "engineInstall.result.notVerified", "Kimlik doğrulanamadı: sıfır, eksik veya genel ve oyun klasörü kimliği farklı. Motoru bir kez açıp kapatın, sonra Yenile'ye basın.", "The identity could not be verified: it is zero, missing, or the global and game folder identities differ. Open and quit the engine once, then press Refresh."),
    ("engineInstallResultCidChanged", "engineInstall.result.cidChanged", "Kimlik değişti: %1$@ → %2$@. Sunucu kayıtlarınızı kontrol edin.", "The identity changed: %1$@ → %2$@. Check your server records."),
    ("engineInstallResultFailed", "engineInstall.result.failed", "Kurulum yapılmadı: %@. Motor değişmedi.", "Not installed: %@. The engine was not changed."),
    ("engineInstallResultRolledBack", "engineInstall.result.rolledBack", "Kurulum geri alındı: %@. Önceki motor yerine kondu ve yedekle doğrulandı.", "The install was rolled back: %@. The previous engine was put back and verified against the backup."),
    ("engineInstallResultRollbackIncomplete", "engineInstall.result.rollbackIncomplete", "KRİTİK: geri alma doğrulanamadı: %@. Yedek silinmedi; elle geri yükleyebilirsiniz.", "CRITICAL: the rollback could not be verified: %@. The backup was kept; you can restore it by hand."),
    ("engineInstallResultCancelled", "engineInstall.result.cancelled", "Kurulum iptal edildi. Geçici dosyalar silindi; motor değişmedi.", "The install was cancelled. Temporary files were removed; the engine was not changed."),
    ("engineInstallResultFetchFailed", "engineInstall.result.fetchFailed", "Sürüm bilgisi alınamadı: %@. Hiçbir şey indirilmedi veya değiştirilmedi.", "The release details could not be read: %@. Nothing was downloaded or changed."),
    ("engineInstallResultBackup", "engineInstall.result.backup", "Yedek: %@", "Backup: %@"),
    ("engineInstallResultLeftovers", "engineInstall.result.leftovers", "Temizlenemeyen öğeler: %@", "Items that could not be cleaned up: %@"),
    ("engineInstallResultQuarantine", "engineInstall.result.quarantine", "Karantina özniteliği kaldırılamadı: %@", "The quarantine attribute could not be removed: %@"),
    ("engineInstallResultIdentityFilesChanged", "engineInstall.result.identityFilesChanged", "Kurulum sırasında bir kimlik dosyası değişti (motor yazmış olabilir); geri alınmadı.", "An identity file changed during the install (the engine may have written it); it was not undone."),
    ("engineInstallResultSkipped", "engineInstall.result.skipped", "Değiştirilmeyen kütüphaneler: %@", "Libraries left unchanged: %@"),
    ("engineInstallFailure", "engineInstall.failure", "%1$@ (kod: %2$@)", "%1$@ (code: %2$@)"),
    ("engineInstallReasonNetwork", "engineInstall.reason.network", "Ağ veya indirme hatası", "Network or download error"),
    ("engineInstallReasonVerification", "engineInstall.reason.verification", "Doğrulama hatası (sürüm bilgisi, boyut veya SHA-256)", "Verification error (release details, size or SHA-256)"),
    ("engineInstallReasonArchive", "engineInstall.reason.archive", "Arşiv, paket veya imza hatası", "Archive, package or signature error"),
    ("engineInstallReasonPermission", "engineInstall.reason.permission", "Yönetici izni gerekli: /Applications yazılamıyor. Uygulamayı Applications klasöründen kurabilir veya izni verebilirsiniz.", "Administrator permission required: /Applications is not writable. You can install the app from the Applications folder or grant the permission."),
    ("engineInstallReasonRunning", "engineInstall.reason.running", "Motor açık veya süreç durumu doğrulanamadı; motoru kapatıp tekrar deneyin", "The engine is running or its process state could not be verified; quit the engine and try again"),
    ("engineInstallReasonLocked", "engineInstall.reason.locked", "Başka bir motor kurulumu sürüyor; bitince tekrar deneyin", "Another engine install is running; try again when it has finished"),
    ("engineInstallReasonTarget", "engineInstall.reason.target", "Motor yolu veya dosya sistemi kurulum için uygun değil", "The engine path or file system is not suitable for the install"),
    ("engineInstallReasonCancelled", "engineInstall.reason.cancelled", "İptal edildi", "Cancelled"),
    ("engineInstallReasonOther", "engineInstall.reason.other", "Kurulum hatası; tekrar deneyin", "Install error; try again"),
    ("engineBackupsTitle", "engineBackups.title", "Motor yedekleri", "Engine backups"),
    ("engineBackupsCaption", "engineBackups.caption", "Uyumlu motor kurulumundan önce alınan yedekler. En yeni 3 yedek tutulur; eskileri yalnız onayınızla silinir. Konum: %@", "Backups taken before installing the compatible engine. The newest 3 are kept; older ones are deleted only with your confirmation. Location: %@"),
    ("engineBackupsEmpty", "engineBackups.empty", "Yedek yok.", "No backups."),
    ("engineBackupsSummary", "engineBackups.summary", "%1$@ yedek, %2$@ eski yedek silinebilir", "%1$@ backups, %2$@ older ones can be deleted"),
    ("engineBackupsKept", "engineBackups.kept", "tutulur", "kept"),
    ("engineBackupsOlder", "engineBackups.older", "eski", "older"),
    ("engineBackupsDelete", "engineBackups.delete", "Eski Yedekleri Sil…", "Delete Older Backups…"),
    ("engineBackupsConfirmTitle", "engineBackups.confirmTitle", "Eski motor yedekleri silinsin mi?", "Delete older engine backups?"),
    ("engineBackupsConfirmMessage", "engineBackups.confirmMessage", "%@ eski yedek kalıcı olarak silinecek. En yeni 3 yedek korunur.", "%@ older backups will be deleted permanently. The newest 3 are kept."),
    ("engineBackupsDeleted", "engineBackups.deleted", "%@ yedek silindi.", "%@ backups deleted."),
    ("engineBackupsPartial", "engineBackups.partial", "Bazı yedekler silinemedi (%@); bilgileri korundu.", "Some backups could not be deleted (%@); their records were kept."),
    ("engineBackupsError", "engineBackups.error", "Yedekler okunamadı (%@).", "The backups could not be read (%@)."),
    ("engineBackupsStale", "engineBackups.stale", "Yedek listesi değişti; silmek için yeniden onaylayın.", "The backup list changed; confirm again to delete."),
    ("engineBackupsBusy", "engineBackups.busy", "Motor kurulumu sürerken yedekler silinemez.", "Backups cannot be deleted while an engine install is running."),
    ("serversGoldsrcCidNotUsed", "servers.goldsrc.cidNotUsed", "CID bu sunucuda kullanılmıyor (GoldSrc 48).", "CID is not used on this server (GoldSrc 48)."),
    ("serversGoldsrcCidNA", "servers.goldsrc.cidNA", "Yok", "N/A"),
    ("serversGoldsrcProtocolGoldSrc", "servers.goldsrc.protocolGoldSrc", "GoldSrc 48", "GoldSrc 48"),
    ("serversGoldsrcProtocolSource", "servers.goldsrc.protocolSource", "Source 49", "Source 49"),
    ("serversGoldsrcProtocolUnknown", "servers.goldsrc.protocolUnknown", "Belirlenemedi", "Undetermined"),
    ("diagnosisGoldsrcStep", "diagnosis.goldsrc.step", "GoldSrc bağlantısı 48", "GoldSrc connect 48"),
    ("diagnosisGoldsrcProtocol", "diagnosis.goldsrc.protocol", "Protokol: %@", "Protocol: %@"),
    ("diagnosisGoldsrcBanned", "diagnosis.goldsrc.banned", "Sunucu bu bağlantıyı yasakladı (ban).", "The server banned this connection."),
    ("diagnosisGoldsrcBanScope", "diagnosis.goldsrc.banScope", "Ban türü (hesap, SteamID veya IP) belirlenemez; bu bir bağlantı veya IP yasağı olabilir. Uygulama banı kaldıramaz.", "The kind of ban (account, SteamID or IP) cannot be determined; it may be a connection or IP ban. The app cannot lift a ban."),
    ("diagnosisGoldsrcRejected", "diagnosis.goldsrc.rejected", "GoldSrc bağlantısı reddedildi; neden: %@", "The GoldSrc connection was rejected; reason: %@"),
    ("diagnosisGoldsrcNoReply", "diagnosis.goldsrc.noReply", "GoldSrc bağlantısı yanıt vermedi.", "The GoldSrc connection got no reply."),
    ("diagnosisGoldsrcIncomplete", "diagnosis.goldsrc.incomplete", "Bağlantı tamamlanmadı.", "The connection did not complete."),
    ("diagnosisGoldsrcNotConfirmed", "diagnosis.goldsrc.notConfirmed", "GoldSrc bağlantı denemesi gönderilmedi: yalnız onayınızla çalışır.", "The GoldSrc connection probe was not sent: it runs only when you confirm it."),
    ("diagnosisGoldsrcServerMessage", "diagnosis.goldsrc.serverMessage", "Sunucu mesajı: %@", "Server message: %@"),
    ("diagnosisGoldsrcAdminTitle", "diagnosis.goldsrc.adminTitle", "Sunucu yöneticisine başvurun", "Contact the server administrator"),
    ("diagnosisGoldsrcAdminText", "diagnosis.goldsrc.adminText", "Yöneticiye aşağıdaki sunucu adını, IP:port bilgisini ve sunucu mesajını iletin.", "Send the administrator the server name, the IP:port and the server message below."),
    ("diagnosisGoldsrcRequest", "diagnosis.goldsrc.request", "Sunucu: %1$@\nAdres: %2$@\nSunucu mesajı: %3$@", "Server: %1$@\nAddress: %2$@\nServer message: %3$@"),
    ("diagnosisGoldsrcCopyRequest", "diagnosis.goldsrc.copyRequest", "Başvuruyu Kopyala", "Copy Request"),
    ("diagnosisGoldsrcJoin", "diagnosis.goldsrc.join", "“Oyuna gir” bu sunucuyu %@ ile açar.", "Join Game opens this server with %@."),
    ("diagnosisGoldsrcNoMessage", "diagnosis.goldsrc.noMessage", "(mesaj yok)", "(no message)"),
    ("diagnosisGoldsrcUnavailableVerdict", "diagnosis.goldsrc.unavailable.verdict", "GoldSrc ban durumu doğrulanamadı.", "The GoldSrc ban status could not be verified."),
    ("diagnosisGoldsrcUnavailableAdvice", "diagnosis.goldsrc.unavailable.advice", "Sunucuya “Oyuna gir” (gs) ile bağlanın, oyundan çıkın, sonra Yenile'ye basın: uygulama motor günlüğünü (engine.log) okur.", "Join the server with Join Game (gs), leave the game, then press Refresh: the app reads the engine log (engine.log)."),
    ("diagnosisGoldsrcUnavailableShort", "diagnosis.goldsrc.unavailable.short", "Doğrulanamadı", "Unverified"),
    ("diagnosisGoldsrcBannedAdvice", "diagnosis.goldsrc.banned.advice", "Sunucu adı, IP:port ve sunucu mesajıyla sunucu yöneticisine başvurun; uygulama banı kaldıramaz.", "Contact the server administrator with the server name, IP:port and the server message; the app cannot lift a ban."),
    ("diagnosisGoldsrcBannedShort", "diagnosis.goldsrc.banned.short", "Sunucu banı", "Server ban"),
    ("diagnosisGoldsrcAcceptedNoClaim", "diagnosis.goldsrc.acceptedNoClaim", "Sunucu boş ticket'lı denemeyi kabul etti; bu deneme ban durumunu doğrulayamaz.", "The server accepted the null-ticket probe; this probe cannot verify the ban status."),
    ("diagnosisGoldsrcProbeLimit", "diagnosis.goldsrc.probeLimit", "Uygulamanın denemesi boş ticket kullanır: sessizlik, ping veya ban metni olmayan ret asla “ban yok” anlamına gelmez.", "The app's probe uses a null ticket: silence, a ping or a refusal without a ban text never means “no ban”."),
    ("diagnosisGoldsrcLogBanned", "diagnosis.goldsrc.logBanned", "Motor günlüğü: sunucu bağlantıyı yasakladı — “%1$@” (%2$@).", "Engine log: the server banned the connection — “%1$@” (%2$@)."),
    ("diagnosisGoldsrcLogDisconnected", "diagnosis.goldsrc.logDisconnected", "Motor günlüğü: sunucu bağlantıyı kesti — “%1$@” (%2$@).", "Engine log: the server ended the connection — “%1$@” (%2$@)."),
    ("diagnosisGoldsrcLogNone", "diagnosis.goldsrc.logNone", "Motor günlüğünde bu sunucu için güncel bir GoldSrc bağlantı kaydı yok.", "The engine log has no recent GoldSrc connection record for this server."),
    ("banStatusGoldSrcUnverified", "ban.status.goldSrcUnverified", "GoldSrc: doğrulanamadı", "GoldSrc: unverified"),
    ("banStatusGoldSrcBanned", "ban.status.goldSrcBanned", "Sunucu banı", "Server ban"),
    ("errorGoldSrcBanUnverified", "error.goldSrcBanUnverified", "GoldSrc ban durumu doğrulanamadı — sunucuya “Oyuna gir” (gs) ile bağlanıp çıkın; uygulama motor günlüğünü okusun.", "GoldSrc ban status could not be verified — join the server with Join Game (gs) and leave; the app reads the engine log."),
    ("errorGoldSrcBanned", "error.goldSrcBanned", "Sunucu bağlantıyı yasakladı (motor günlüğü).", "The server banned the connection (engine log)."),
    ("suggestionGoldSrcBanUnverified", "suggestion.goldSrcBanUnverified", "“Oyuna gir”e basın (gs ile bağlanır ve engine.log yazar), oyundan ana menüde çıkın, sonra Yenile'ye basın.", "Press Join Game (it connects with gs and writes engine.log), leave the game at the main menu, then press Refresh."),
    ("suggestionGoldSrcBanned", "suggestion.goldSrcBanned", "Sunucu adı, IP:port ve sunucu mesajıyla yöneticiye başvurun; ban türü (hesap, SteamID veya IP) belirlenemez.", "Contact the server administrator with the server name, IP:port and the server message; the ban kind (account, SteamID or IP) cannot be determined."),
    ("shareCardStatus", "shareCard.status", "DURUM", "Status"),
    ("shareCardBanType", "shareCard.banType", "BAN TİPİ", "Ban type"),
    ("shareCardStatusBanned", "shareCard.status.banned", "Ban var", "Banned"),
    ("shareCardStatusClear", "shareCard.status.clear", "Ban yok", "Not banned"),
    ("shareCardStatusUnverified", "shareCard.status.unverified", "Doğrulanamadı", "Could not be verified"),
    ("shareCardStatusNotChecked", "shareCard.status.notChecked", "Kontrol edilmedi", "Not checked"),
    ("shareCardBanTypeIP", "shareCard.banType.ip", "IP banı", "IP ban"),
    ("shareCardBanTypeIPRange", "shareCard.banType.ipRange", "IP aralık banı", "IP range ban"),
    ("shareCardBanTypeCID", "shareCard.banType.cid", "CID banı", "CID ban"),
    ("shareCardBanTypeGoldSrc", "shareCard.banType.goldSrc", "Sunucu bağlantı banı (tür belirsiz)", "Server connection ban (type unknown)"),
    ("shareCardBanTypeUnknown", "shareCard.banType.unknown", "Belirlenemedi", "Could not be determined"),
    ("shareCardQRStatusOnly", "shareCard.qr.statusOnly", "QR: durum özeti, CID içermez", "QR: status summary, no CID"),
    ("steamJoinMenu", "steam.join.menu", "Şunla gir", "Join with"),
    ("steamJoinStandard", "steam.join.standard", "Standart", "Standard"),
    ("steamJoinSteamAuth", "steam.join.steamAuth", "Steam kimliğiyle", "With Steam identity"),
    ("steamJoinRecommended", "steam.join.recommended", "Önerilen", "Recommended"),
    ("steamJoinSettings", "steam.join.settings", "Steam broker ayarları…", "Steam broker settings…"),
    ("steamJoinDisabledHint", "steam.join.disabledHint", "Ayarlar › Bağlantı Yolları’ndan Steam broker yolunu seçin", "Choose the Steam broker path in Settings › Connection Paths"),
    ("steamConsentTitle", "steam.consent.title", "Steam kimliğiyle bağlanılsın mı?", "Connect with your Steam identity?"),
    ("steamConsentMessage", "steam.consent.message", "Steam kimliğiyle bağlantı, bu sunucuya gerçek Steam hesabınızın kimliğini (SteamID) bildirir. Sunucu yöneticisi bu kimliği Steam hesabınıza bağlayabilir. Oyunda görünen isim değişmez.", "Connecting with your Steam identity reports the identity (SteamID) of your real Steam account to this server. The server administrator can link this identity to your Steam account. The name shown in the game does not change."),
    ("steamConsentConfirm", "steam.consent.confirm", "Onayla ve bağlan", "Confirm and Connect"),
    ("steamReplaceTitle", "steam.replace.title", "Açık oyun değiştirilsin mi?", "Replace the running game?"),
    ("steamBadgeOk", "steam.badge.ok", "Steam ✓", "Steam ✓"),
    ("steamBadgeFailed", "steam.badge.failed", "Steam ✗", "Steam ✗"),
    ("steamBadgeOkHelp", "steam.badge.okHelp", "Steam kimliğiyle son bağlantı sunucu tarafından kabul edildi.", "The last connection with a Steam identity was accepted by the server."),
    ("steamBadgeFailedHelp", "steam.badge.failedHelp", "Steam kimliğiyle son bağlantıyı sunucu reddetti.", "The last connection with a Steam identity was refused by the server."),
    ("steamStateNotConfigured", "steam.state.notConfigured", "Broker yapılandırılmadı", "Broker not configured"),
    ("steamStateNotRunning", "steam.state.notRunning", "Broker çalışmıyor", "Broker not running"),
    ("steamStateListening", "steam.state.listening", "Broker dinleniyor", "Broker listening"),
    ("steamStateUnreachable", "steam.state.unreachable", "Broker erişilemiyor", "Broker unreachable"),
    ("steamStateSessionMissing", "steam.state.sessionMissing", "Steam oturumu gerekli", "Steam session required"),
    ("steamErrorStart", "steam.error.start", "Steam broker başlatılamadı.", "The Steam broker could not be started."),
    ("steamErrorUnreachable", "steam.error.unreachable", "Steam broker kendi portunu dinlemiyor.", "The Steam broker is not listening on its port."),
    ("steamSettingsSection", "steam.settings.section", "Bağlantı Yolları", "Connection Paths"),
    ("steamSettingsCaption", "steam.settings.caption", "Steam broker, sizin belirlediğiniz üçüncü taraf yerel bir araçtır. Uygulama yalnızca seçtiğiniz ikiliyi çalıştırır; Steam kimlik bilgisini asla saklamaz veya okumaz.", "The Steam broker is a third-party local tool you provide. The app only runs the binary you choose; it never stores or reads Steam credentials."),
    ("steamSettingsPath", "steam.settings.path", "Broker ikilisi", "Broker binary"),
    ("steamSettingsBrowse", "steam.settings.browse", "Gözat…", "Choose…"),
    ("steamSettingsPort", "steam.settings.port", "Port", "Port"),
    ("steamSettingsStatus", "steam.settings.status", "Durum", "Status"),
    ("steamSettingsStart", "steam.settings.start", "Broker'ı başlat", "Start Broker"),
    ("steamSettingsStop", "steam.settings.stop", "Broker'ı durdur", "Stop Broker"),
    ("steamSettingsValidate", "steam.settings.validate", "Yolu doğrula", "Check Path"),
    ("steamPathValid", "steam.path.valid", "Dosya var ve çalıştırılabilir.", "The file exists and is executable."),
    ("steamPathMissing", "steam.path.missing", "Dosya bulunamadı.", "The file was not found."),
    ("steamPathNotExecutable", "steam.path.notExecutable", "Dosya çalıştırılabilir değil.", "The file is not executable."),
    ("steamPathEmpty", "steam.path.empty", "Yol belirtilmedi.", "No path set."),
    ("steamSettingsArgument", "steam.settings.argument", "Buradan başlatıldığında broker'a tek argüman verilir: aşağıdaki ayarların host:port değeri (örn. %@). Broker bu argümanı kabul etmelidir.", "When started from here, the broker gets one argument: host:port of the settings below (for example %@). It must accept that argument."),
    ("steamJoinSteamAuthStart", "steam.join.steamAuthStart", "Steam kimliğiyle (broker’ı başlat)", "With Steam identity (start broker)"),
    ("steamSettingsUseFound", "steam.settings.useFound", "Bulunan broker’ı kullan", "Use Found Broker"),
    ("steamSettingsUseFoundTitle", "steam.settings.useFoundTitle", "Bu broker kullanılsın mı?", "Use this broker?"),
    ("steamSettingsUseFoundMessage", "steam.settings.useFoundMessage", "Aşağıdaki yol Steam broker yolu olarak kaydedilecek:\n%@", "The path below will be saved as the Steam broker path:\n%@"),
    ("steamSettingsNotFound", "steam.settings.notFound", "Bilinen konumlarda broker bulunamadı.", "No broker was found in the usual places."),
    ("steamSettingsFoundOther", "steam.settings.foundOther", "Başka bir broker bulundu: %@. Belirlediğiniz yol korunur.", "Another broker was found: %@. The path you set is kept."),
    ("steamErrorSettingsHint", "steam.error.settingsHint", "Ayarlar › Bağlantı Yolları’ndaki broker yolunu kontrol edin.", "Check the broker path in Settings › Connection Paths."),
    ("steamJoinSteamAuthRestart", "steam.join.steamAuthRestart", "Steam kimliğiyle (broker’ı yeniden başlat)", "With Steam identity (restart broker)"),
    ("steamStateStale", "steam.state.stale", "Broker eski (Steam yeniden başladı)", "Broker outdated (Steam restarted)"),
    ("steamSettingsStale", "steam.settings.stale", "Steam yeniden başladı — broker’ı yeniden başlatın", "Steam restarted — restart the broker"),
    ("steamSettingsRestart", "steam.settings.restart", "Yeniden başlat", "Restart"),
    ("steamErrorStale", "steam.error.stale", "Çalışan broker Steam’den önce başlatılmış ve uygulama onu değiştiremez. Durdurup yeniden deneyin.", "The running broker was started before Steam and cannot be replaced by the app. Stop it, then try again."),
    ("serversColumnCountry", "servers.column.country", "Ülke", "Country"),
    ("serversColumnCountryHelp", "servers.column.countryHelp", "Ülkeye göre sırala", "Sort by country"),
    ("serversCountryUnknown", "servers.country.unknown", "Bilinmiyor", "Unknown"),
    ("serversCountryRefresh", "servers.country.refresh", "Ülkeyi yenile", "Refresh Country"),
    ("settingsCountryLookup", "settings.countryLookup", "GameTracker kullan (ülke, sıra, aktiflik)", "Use GameTracker (country, rank, activity)"),
    ("settingsCountryLookupCaption", "settings.countryLookupCaption", "Ülke ve sunucu bilgisi için sunucu adresi gametracker.com’a gönderilir.", "The server address is sent to gametracker.com for the country and server information."),
    ("gtTitle", "gt.title", "GameTracker", "GameTracker"),
    ("gtRank", "gt.rank", "Sıra", "Rank"),
    ("gtLastScanned", "gt.lastScanned", "Son tarama", "Last scanned"),
    ("gtPlayers", "gt.players", "Oyuncu", "Players"),
    ("gtBots", "gt.bots", "Bot", "Bots"),
    ("gtAverage", "gt.average", "Aylık ortalama", "Average (past month)"),
    ("gtManager", "gt.manager", "Server Manager", "Server Manager"),
    ("gtClan", "gt.clan", "Clan", "Clan"),
    ("gtOpen", "gt.open", "GameTracker sayfasını aç", "Open GameTracker page"),
    ("gtUnavailable", "gt.unavailable", "GameTracker bilgisi alınamadı", "GameTracker information unavailable"),
    ("gtPrivacy", "gt.privacy", "Sunucu adresi gametracker.com’a gönderilir.", "The server address is sent to gametracker.com."),
    ("gtOff", "gt.off", "GameTracker, Ayarlar’da kapalı.", "GameTracker is switched off in Settings."),
    ("topbarLastUpdated", "topbar.lastUpdated", "Son güncelleme: %@", "Last updated: %@"),
    ("topbarUpdating", "topbar.updating", "Güncelleniyor…", "Updating…"),
    ("settingsServerList", "settings.serverList", "Sunucu listesi", "Server List"),
    ("settingsAutoRefresh", "settings.autoRefresh", "Otomatik yenile", "Auto refresh"),
    ("settingsAutoRefreshCaption", "settings.autoRefreshCaption", "Uygulama açıkken seçilen aralıkta her sunucudan oyuncu ve harita bilgisi istenir. Az miktarda ağ kullanır; GameTracker’a otomatik istek yapılmaz.", "While the app is open, every server is asked for its players and map at the chosen interval. This uses a little network; GameTracker is never asked automatically."),
    ("settingsAutoRefreshInterval", "settings.autoRefreshInterval", "Aralık", "Interval"),
    ("settingsAutoRefreshMinutes", "settings.autoRefreshMinutes", "%@ dk", "%@ min"),
    ("settingsRefreshNow", "settings.refreshNow", "Şimdi yenile", "Refresh Now"),
    ("serversColumnMap", "servers.column.map", "Harita", "Map"),
    ("serversColumnPlayers", "servers.column.players", "Oyuncu", "Players"),
    ("serversColumnPing", "servers.column.ping", "Ping", "Ping"),
    ("serversColumnMapHelp", "servers.column.mapHelp", "Haritaya göre sırala", "Sort by map"),
    ("serversColumnPlayersHelp", "servers.column.playersHelp", "Oyuncu sayısına göre sırala", "Sort by players"),
    ("serversColumnPingHelp", "servers.column.pingHelp", "Pinge göre sırala", "Sort by ping"),
    ("serversSortAscending", "servers.sort.ascending", "artan sıralı", "sorted ascending"),
    ("serversSortDescending", "servers.sort.descending", "azalan sıralı", "sorted descending"),
    ("serverDetailsMenu", "server.detailsMenu", "Sunucu ayrıntıları", "Server details"),
    ("settingsHoverPreviews", "settings.hoverPreviews", "Hover önizlemeleri", "Hover previews"),
    ("settingsHoverPreviewsCaption", "settings.hoverPreviewsCaption", "İmleci bir saniye bir haritanın veya sunucu adının üzerinde tutunca önizleme açılır. Aynı bilgi sunucu ayrıntılarında da var.", "Rest the pointer on a map or a server name for a second to preview it. The same information is in the server details."),
    ("hoverNoInfo", "hover.noInfo", "GameTracker bilgisi yok", "No GameTracker information"),
    ("hoverOpenOnGameTracker", "hover.openOnGameTracker", "GameTracker’da aç", "Open on GameTracker"),
    ("serversColumnMapImage", "servers.column.mapImage", "Harita resmi", "Map image"),
]

# InfoPlist.strings of every language: the Turkish product name for `tr`, the English one everywhere else.
PRODUCT_NAMES = {"tr": "Cybokron Oyuncu Kimlik Kartı"}
DEFAULT_PRODUCT_NAME = "Cybokron Player Identity"


def infoplist(lang):
    name = PRODUCT_NAMES.get(lang, DEFAULT_PRODUCT_NAME)
    return {"CFBundleDisplayName": name, "CFBundleName": name}


# §41 Siri / Shortcuts phrases (AppShortcuts.strings), in file order. The key is the phrase written in the code,
# with `${applicationName}` for `\(.applicationName)`. The values of every language (tr and en included) live in
# tools/l10n/shortcuts/<lang>.json; untranslated languages carry the English phrase as a placeholder.
SHORTCUT_PHRASES = [
    # Check server ban
    "intent.phrase.checkBan ${applicationName}",
    "intent.phrase.checkBanShort ${applicationName}",
    # Show my CID
    "intent.phrase.showCID ${applicationName}",
    "intent.phrase.showIdentity ${applicationName}",
    # Refresh
    "intent.phrase.refresh ${applicationName}",
    "intent.phrase.refreshBans ${applicationName}",
    # §66.4 Diagnose server
    "intent.phrase.diagnose ${applicationName}",
    "intent.phrase.diagnoseConnection ${applicationName}",
    # §66.4 Copy diagnosis report
    "intent.phrase.copyReport ${applicationName}",
    "intent.phrase.copyDiagnosis ${applicationName}",
]


ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCE = os.path.abspath(__file__)
JSON_DIR = os.path.join(ROOT, "tools", "l10n")
SHORTCUTS_DIR = os.path.join(JSON_DIR, "shortcuts")
APPLICATION_NAME = "${applicationName}"
RESOURCES = os.path.join(ROOT, "PlayerIdentity", "Resources")
HEADER = "/* Generated by tools/l10n_keys.py — do not edit by hand. */"

# §62: the 24 UI languages. `tr`/`en` come from KEYS; the rest from tools/l10n/<lang>.json.
LANGUAGES = ["tr", "en", "de", "fr", "es", "it", "pt", "nl", "sv", "pl", "cs", "ro", "hu", "el", "bg",
             "uk", "ru", "ar", "fa", "hi", "zh-Hans", "ja", "ko", "id",
             "az", "vi"]
JSON_LANGUAGES = LANGUAGES[2:]

# Same conversion grammar as tools/check-l10n-parity.sh.
SPECIFIER = re.compile(r"%(?:\d+\$)?[-+ #0']*\d*(?:\.\d+)?(?:hh|h|ll|l|q|z|t|j|L)?([@dDiuUxXoOfFeEgGcCsSpaA%])")


def escape(text):
    return text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def specifiers(text):
    return sorted(m.group(1) for m in SPECIFIER.finditer(text) if m.group(1) != "%")


def write(path, content):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(content)


def json_path(lang):
    return os.path.join(JSON_DIR, f"{lang}.json")


def load_json(lang):
    with open(json_path(lang), encoding="utf-8") as fh:
        return json.load(fh)


def dump_json(lang, table):
    write(json_path(lang), json.dumps(table, ensure_ascii=False, indent=2, sort_keys=True) + "\n")


def shortcuts_path(lang):
    return os.path.join(SHORTCUTS_DIR, f"{lang}.json")


def load_shortcuts():
    """Every language's Siri/Shortcuts phrases: phrase key -> value; `None` when the file is missing or unreadable."""
    result = {}
    for lang in LANGUAGES:
        try:
            with open(shortcuts_path(lang), encoding="utf-8") as fh:
                table = json.load(fh)
            result[lang] = table if isinstance(table, dict) else None
        except (OSError, ValueError):
            result[lang] = None
    return result


def strings_file(pairs):
    lines = [HEADER, ""] + [f'"{key}" = "{escape(value)}";' for key, value in pairs]
    return "\n".join(lines) + "\n"


def tables():
    """Every language's table: key -> value (tr/en from KEYS, the rest from JSON)."""
    result = {"tr": {k[1]: k[2] for k in KEYS}, "en": {k[1]: k[3] for k in KEYS}}
    for lang in JSON_LANGUAGES:
        result[lang] = load_json(lang)
    return result


def outputs(all_tables, shortcuts):
    """Path -> content of every generated file. Localizable.strings follow the KEYS order."""
    files = {}
    swift = ["// Generated by tools/l10n_keys.py — do not edit by hand.", "",
             "/// Every localization key (§18.2). Keys are English; values live in `<lang>.lproj/Localizable.strings`.",
             "enum L10nKey: String, CaseIterable, Sendable {"]
    swift += [f'    case {case} = "{key}"' for case, key, _, _ in KEYS]
    swift += ["}", ""]
    files[os.path.join(ROOT, "PlayerIdentity", "Core", "L10nKey.swift")] = "\n".join(swift)

    for lang in LANGUAGES:
        table = all_tables[lang]
        pairs = [(k[1], table[k[1]]) for k in KEYS if k[1] in table]
        files[os.path.join(RESOURCES, f"{lang}.lproj", "Localizable.strings")] = strings_file(pairs)

    for lang in LANGUAGES:
        files[os.path.join(RESOURCES, f"{lang}.lproj", "InfoPlist.strings")] = strings_file(infoplist(lang).items())
        files[os.path.join(RESOURCES, f"{lang}.lproj", "AppShortcuts.strings")] = strings_file(
            (key, shortcuts[lang][key]) for key in SHORTCUT_PHRASES)
    return files


def shortcut_problems(shortcuts):
    """`lang: phrase` problems of the Siri/Shortcuts phrases: missing file, key set differing from `en`, empty
    values, a phrase without `${applicationName}`."""
    found = [f"source: duplicate shortcut phrase {key}"
             for key in sorted({k for k in SHORTCUT_PHRASES if SHORTCUT_PHRASES.count(k) > 1})]
    reference = shortcuts.get("en")
    keys = set(reference) if reference is not None else set(SHORTCUT_PHRASES)
    if reference is not None and keys != set(SHORTCUT_PHRASES):
        found += [f"en: {key} (shortcut phrase missing)" for key in SHORTCUT_PHRASES if key not in keys]
        found += [f"en: {key} (unknown shortcut phrase)" for key in sorted(keys - set(SHORTCUT_PHRASES))]
    for lang in LANGUAGES:
        table = shortcuts[lang]
        if table is None:
            found.append(f"{lang}: tools/l10n/shortcuts/{lang}.json (missing or unreadable)")
            continue
        found += [f"{lang}: {key} (shortcut phrase missing)" for key in SHORTCUT_PHRASES if key in keys and key not in table]
        if lang != "en":
            found += [f"{lang}: {key} (extra shortcut phrase)" for key in sorted(set(table) - keys)]
        for key in [k for k in SHORTCUT_PHRASES if k in table]:
            value = table[key]
            if not isinstance(value, str) or not value.strip():
                found.append(f"{lang}: {key} (empty shortcut phrase)")
            elif value.count(APPLICATION_NAME) != 1:
                found.append(f"{lang}: {key} (needs {APPLICATION_NAME} exactly once)")
    return found


def problems(all_tables):
    """`lang: key` problems: duplicates, missing/extra keys, empty values, format specifier mismatches."""
    found = []
    cases = [k[0] for k in KEYS]
    keys = [k[1] for k in KEYS]
    for case in sorted({c for c in cases if cases.count(c) > 1}):
        found.append(f"source: duplicate case {case}")
    for key in sorted({k for k in keys if keys.count(k) > 1}):
        found.append(f"source: duplicate key {key}")
    reference = all_tables["en"]
    for lang in LANGUAGES:
        table = all_tables[lang]
        for key in [k for k in keys if k not in table]:
            found.append(f"{lang}: {key} (missing)")
        for key in sorted(set(table) - set(keys)):
            found.append(f"{lang}: {key} (extra)")
        for key in [k for k in keys if k in table]:
            value = table[key]
            if not isinstance(value, str) or not value.strip():
                found.append(f"{lang}: {key} (empty)")
            elif specifiers(value) != specifiers(reference[key]):
                found.append(f"{lang}: {key} (format specifiers differ from en)")
    return found


def generate():
    all_tables = tables()
    shortcuts = load_shortcuts()
    found = problems(all_tables) + shortcut_problems(shortcuts)
    if found:
        print("\n".join(found))
        print(f"FAILED: {len(found)} problem(s); nothing written")
        return 1
    for path, content in outputs(all_tables, shortcuts).items():
        write(path, content)
    print(f"{len(KEYS)} keys, {len(LANGUAGES)} languages")
    return 0


def check():
    all_tables = tables()
    shortcuts = load_shortcuts()
    found = problems(all_tables) + shortcut_problems(shortcuts)
    if not found:
        for path, content in outputs(all_tables, shortcuts).items():
            if not os.path.exists(path):
                found.append(f"{os.path.relpath(path, ROOT)}: missing (run python3 tools/l10n_keys.py)")
                continue
            with open(path, encoding="utf-8", newline="") as fh:
                current = fh.read()
            if current != content:
                found.append(f"{os.path.relpath(path, ROOT)}: out of date (run python3 tools/l10n_keys.py)")
    if found:
        print("\n".join(found))
        print(f"FAILED: {len(found)} problem(s)")
        return 1
    print("OK")
    return 0


def default_case(key):
    parts = [p for p in re.split(r"[^A-Za-z0-9]+", key) if p]
    return parts[0] + "".join(p[:1].upper() + p[1:] for p in parts[1:]) if parts else ""


def add(key, en, tr, case=None):
    case = case or default_case(key)
    errors = []
    if not key or not key.strip():
        errors.append("the key is empty")
    if not en.strip() or not tr.strip():
        errors.append("--en and --tr must not be empty")
    if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", case or ""):
        errors.append(f"invalid Swift case name {case!r} (use --case)")
    if any(k[1] == key for k in KEYS):
        errors.append(f"key already exists: {key}")
    if any(k[0] == case for k in KEYS):
        errors.append(f"Swift case already exists: {case} (use --case)")
    if specifiers(en) != specifiers(tr):
        errors.append("--en and --tr have different format specifiers")
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 2

    with open(SOURCE, encoding="utf-8") as fh:
        source = fh.read()
    start = source.index("\nKEYS = [\n")
    end = source.index("\n]\n", start)
    literal = ", ".join(json.dumps(v, ensure_ascii=False) for v in (case, key, tr, en))
    source = source[:end] + f"\n    ({literal})," + source[end:]
    write(SOURCE, source)
    KEYS.append((case, key, tr, en))

    for lang in JSON_LANGUAGES:
        table = load_json(lang)
        if key not in table:
            table[key] = en
            dump_json(lang, table)
            print(f"translation needed: {lang}")
    print(f"added {key} ({case})")
    return generate()


def main(argv=None):
    parser = argparse.ArgumentParser(
        prog="l10n_keys.py",
        description="Generate the 24 Localizable.strings, InfoPlist.strings and AppShortcuts.strings files and "
                    "L10nKey.swift from one source (spec §63).")
    parser.add_argument("--check", action="store_true",
                        help="write nothing; exit 1 with a `lang: key` list on missing/extra/empty values or stale files")
    parser.add_argument("--add", metavar="KEY", help="add a key (needs --en and --tr)")
    parser.add_argument("--en", metavar="TEXT", help="English value for --add (placeholder for untranslated languages)")
    parser.add_argument("--tr", metavar="TEXT", help="Turkish value for --add")
    parser.add_argument("--case", metavar="NAME", help="Swift case name for --add (default: camelCase of the key)")
    args = parser.parse_args(argv)
    if args.add is not None:
        if args.check or args.en is None or args.tr is None:
            parser.error("--add needs --en and --tr and can't be combined with --check")
        return add(args.add, args.en, args.tr, args.case)
    if args.en is not None or args.tr is not None or args.case is not None:
        parser.error("--en, --tr and --case are only valid with --add")
    return check() if args.check else generate()


if __name__ == "__main__":
    sys.exit(main())
