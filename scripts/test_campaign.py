"""Exercise the remote campaign parser without contacting the live site."""
import unittest

import test_release_quality
from test_release_quality import block, source


class CampaignChecks(unittest.TestCase):
    swift = test_release_quality.NativeReleaseRegressions.swift

    def test_storefront_eligibility_and_midnight(self):
        fixture = '{  "version": 1,  "enabled": true,  "startsAt": "2027-01-01T00:00:00+08:00",  "endsAt": "2027-02-01T00:00:00+08:00",  "storefront": "CHN",  "currency": "CNY",  "badge": {    "zh-Hans": "限时优惠",    "zh-Hant": "限時優惠",    "en": "Limited offer",    "ja": "期間限定",    "ko": "기간 한정"  },  "yearly": { "sale": 18, "regular": 28 },  "lifetime": { "sale": 38, "regular": 58 }}'
        code = '''
        import Foundation
        struct MembershipCampaign: Decodable, Equatable { POLICY }
        let json = #"""
        CONFIG
        """#
        func decode(_ text: String) -> MembershipCampaign? {
            MembershipCampaign.decode(Data(text.utf8))
        }
        let campaign = decode(json)!
        assert(campaign.label(for: "zh-Hans") == "限时优惠")
        assert(decode("invalid") == nil)
        assert(decode(json.replacingOccurrences(of: "true", with: "false")) == nil)
        assert(decode(json.replacingOccurrences(of: "2027-02-01", with: "2026-02-01")) == nil)
        assert(decode(json.replacingOccurrences(of: "2027-02-01", with: "2027-02-05"))!.clock(campaign.endsAt).days == 4)
        assert(decode(json.replacingOccurrences(of: "限时优惠", with: "新年特惠"))!.label(for: "zh-Hans") == "新年特惠")
        let start = ISO8601DateFormatter().date(from: "2026-12-31T16:00:00Z")!
        let end = ISO8601DateFormatter().date(from: "2027-01-31T16:00:00Z")!
        func eligible(_ date: Date, _ region: String? = "CHN", _ currency: String = "CNY",
                      _ price: Decimal = 38, _ yearly: Bool = false, _ intro: Decimal? = nil) -> Bool {
            campaign.matches(date: date, country: region, currency: currency, yearly: yearly,
                                 price: price, eligibleIntro: intro)
        }
        assert(!eligible(start - 1) && eligible(start) && eligible(end - 1) && !eligible(end))
        assert(!eligible(start, nil) && !eligible(start, "USA") && !eligible(start, "CHN", "USD"))
        assert(!eligible(start, "CHN", "CNY", 58))
        assert(!eligible(start, "CHN", "CNY", 28, true))
        assert(eligible(start, "CHN", "CNY", 28, true, 18))
        assert(!eligible(start, "CHN", "CNY", 28, true, 12))
        assert(campaign.clock(start).days == 31)
        assert(campaign.clock(end - 1).time == "00:00:01")
        assert(campaign.clock(end + 5).time == "00:00:00")
        print("campaign passed")
        '''.replace("POLICY", block(source("Store/PaywallView.swift"), "struct MembershipCampaign:")).replace("CONFIG", fixture)
        self.assertIn("campaign passed", self.swift(code))
