//
// Copyright 2025 Element Creations Ltd.
// Copyright 2022-2025 New Vector Ltd.
//
// SPDX-License-Identifier: AGPL-3.0-only OR LicenseRef-Element-Commercial.
// Please see LICENSE files in the repository root for full details.
//

import Foundation
import Kingfisher

nonisolated extension ImageCache {
    static var onlyInMemory: ImageCache {
        let result = ImageCache.default
        result.memoryStorage.config.keepWhenEnteringBackground = true
        result.diskStorage.config.sizeLimit = 1
        #if targetEnvironment(macCatalyst)
        // Long-running Mac Catalyst sessions don't get iOS memory warnings or suspension,
        // so cap Kingfisher's in-memory image cache instead of letting it grow to 25% of macOS RAM.
        result.memoryStorage.config.totalCostLimit = 100 * 1024 * 1024
        result.memoryStorage.config.countLimit = 250
        result.memoryStorage.config.expiration = .seconds(30 * 60)
        result.memoryStorage.config.cleanInterval = 5 * 60
        #endif
        return result
    }
    
    static var onlyOnDisk: ImageCache {
        let result = ImageCache.default
        result.memoryStorage.config.totalCostLimit = 1
        return result
    }
}
