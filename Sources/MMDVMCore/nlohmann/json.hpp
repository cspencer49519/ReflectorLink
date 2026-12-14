// ReflectorLink shim for nlohmann::json: MMDVMHost's control classes only build flat status objects
// (json["key"] = value) and hand them to WriteJSON(). This records them as key → text so the Swift side
// gets the same call start/end events MMDVMHost publishes to dashboards.
#pragma once

#include <map>
#include <sstream>
#include <string>

namespace nlohmann {

class json {
public:
    json() {}

    json& operator[](const std::string& key) { return m_children[key]; }
    json& operator[](const char* key) { return m_children[std::string(key)]; }

    json& operator=(const std::string& v) { m_value = v; return *this; }
    json& operator=(const char* v) { m_value = v ? v : ""; return *this; }
    json& operator=(bool v) { m_value = v ? "true" : "false"; return *this; }
    json& operator=(int v) { m_value = std::to_string(v); return *this; }
    json& operator=(unsigned int v) { m_value = std::to_string(v); return *this; }
    json& operator=(long v) { m_value = std::to_string(v); return *this; }
    json& operator=(unsigned long v) { m_value = std::to_string(v); return *this; }
    json& operator=(float v) { std::ostringstream s; s << v; m_value = s.str(); return *this; }
    json& operator=(double v) { std::ostringstream s; s << v; m_value = s.str(); return *this; }
    json& operator=(const json& o) { m_value = o.m_value; m_children = o.m_children; return *this; }

    /// "key=value\n" lines, nested objects as "key.sub=value".
    std::string flatten(const std::string& prefix = "") const {
        std::string out;
        for (const auto& kv : m_children) {
            std::string k = prefix.empty() ? kv.first : prefix + "." + kv.first;
            if (!kv.second.m_children.empty())
                out += kv.second.flatten(k);
            else
                out += k + "=" + kv.second.m_value + "\n";
        }
        return out;
    }

    std::string dump(int = -1) const { return flatten(); }

private:
    std::string m_value;
    std::map<std::string, json> m_children;
};

}  // namespace nlohmann
