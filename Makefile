SWIFTFORMAT := $(if $(wildcard ../../.tools/bin/swiftformat),../../.tools/bin/swiftformat,swiftformat)
SWIFTLINT := $(if $(wildcard ../../.tools/bin/swiftlint),../../.tools/bin/swiftlint,swiftlint)
AVERY = Lume/Services/Network/AveryImport.swift Lume/Views/AveryImportSection.swift Scripts/AveryChecks.swift
.PHONY: format lint test
format:
	$(SWIFTFORMAT) $(AVERY) --cache ignore
lint:
	$(SWIFTFORMAT) $(AVERY) --lint --cache ignore
	$(SWIFTLINT) lint --strict --no-cache $(AVERY)
	plutil -lint Lume.xcodeproj/project.pbxproj Lume/Info.plist Lume/Avery-Sideload.entitlements Lume/Lume-iOS.entitlements
test:
	mkdir -p .build
	swiftc -module-cache-path .build/modules -default-isolation MainActor Lume/Services/Network/AveryImport.swift Lume/Services/Network/M3UParser.swift Lume/Models/LiveStream.swift Scripts/AveryChecks.swift -o .build/avery-checks
	.build/avery-checks
