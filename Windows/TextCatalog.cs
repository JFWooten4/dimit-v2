using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Web.Script.Serialization;

namespace Dimit {
    sealed class TextCatalog {
        readonly string language;
        readonly Dictionary<string,object> strings;
        public TextCatalog(string language) {
            this.language = language == "system" ? CultureInfo.CurrentUICulture.TwoLetterISOLanguageName : language;
            using (var reader = new StreamReader(typeof(TextCatalog).Assembly.GetManifestResourceStream("Strings"))) {
                var catalog = new JavaScriptSerializer().Deserialize<Dictionary<string,object>>(reader.ReadToEnd());
                strings = (Dictionary<string,object>)catalog["strings"];
            }
        }
        public string Get(string key, string fallback) {
            if (language != "ru" && language != "uz") return fallback;
            object entry;
            if (!strings.TryGetValue(key,out entry)) return fallback;
            var translations = (Dictionary<string,object>)((Dictionary<string,object>)entry)["localizations"];
            if (!translations.TryGetValue(language,out entry)) return fallback;
            var unit = (Dictionary<string,object>)((Dictionary<string,object>)entry)["stringUnit"];
            return (string)unit["value"];
        }
    }
}
