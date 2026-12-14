// ReflectorLink shim replacing MMDVMHost's Log.h: same declarations, logging goes to the Swift side.
#if !defined(LOG_H)
#define	LOG_H

#include <string>

#include <nlohmann/json.hpp>

#define	LogDebug(fmt, ...)	Log(1U, fmt, ##__VA_ARGS__)
#define	LogMessage(fmt, ...)	Log(2U, fmt, ##__VA_ARGS__)
#define	LogInfo(fmt, ...)	Log(3U, fmt, ##__VA_ARGS__)
#define	LogWarning(fmt, ...)	Log(4U, fmt, ##__VA_ARGS__)
#define	LogError(fmt, ...)	Log(5U, fmt, ##__VA_ARGS__)
#define	LogFatal(fmt, ...)	Log(6U, fmt, ##__VA_ARGS__)

extern void Log(unsigned int level, const char* fmt, ...);

extern void LogInitialise(unsigned int displayLevel, unsigned int mqttLevel);
extern void LogFinalise();

extern void WriteJSON(const std::string& topLevel, nlohmann::json& json);

#endif
