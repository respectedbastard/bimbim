package version

// Daemon задаётся при сборке через -ldflags.
var Daemon = "dev"

// API увеличивается при несовместимых изменениях proto-контракта.
const API = 1
