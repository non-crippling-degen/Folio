// SPDX-License-Identifier: GPL-3.0-or-later
import os

/// Frontend log, readable in Console under the Folio subsystem. Core output
/// goes to ~/Library/Logs/Folio/Core.log instead.
let log = Logger(subsystem: "Folio", category: "app")
