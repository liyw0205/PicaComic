class Zaimanhua extends ComicSource {
    name = "再漫画"
    key = "zaimanhua"
    version = "1.0.0"
    minAppVersion = "4.0.0"
    url = "https://raw.githubusercontent.com/liyw0205/pica_configs/master/zaimanhua.js"
    account = null
    baseUrl = "https://v4api.zaimanhua.com"

    async request(path) {
        let res = await Network.get(this.baseUrl + path + "&channel=pc&app_name=zmh&version=1.0.0&timestamp=0&uid=0")
        if (res.status !== 200) throw "Zaimanhua HTTP " + res.status
        let json = JSON.parse(res.body)
        if (Number(json.errno) !== 0 || !json.data) throw "Zaimanhua API: " + (json.errmsg || json.errno)
        return json.data
    }

    parseComic(c) {
        if (!c.comic_py || !c.title || !c.cover) throw "Invalid Zaimanhua comic"
        return {id: String(c.comic_py), title: c.title, cover: c.cover, subTitle: c.authors || ""}
    }

    async list(path, page) {
        let data = await this.request(path)
        if (Array.isArray(data)) return {comics: data.map(c => this.parseComic(c)), maxPage: data.length ? null : page}
        if (!Array.isArray(data.list)) throw "Missing Zaimanhua list"
        let total = Number(data.total)
        return {comics: data.list.map(c => this.parseComic(c)),
            maxPage: Number.isFinite(total) ? Math.ceil(total / 24) : (data.list.length < 24 ? page : null)}
    }

    explore = [{
        title: "再漫画人气榜", type: "multiPageComicList",
        load: (page) => this.list(`/app/v1/comic/rank/list?tag_id=0&by_time=0&rank_type=0&page=${page}&size=24`, page)
    }]

    search = {
        optionList: [],
        load: (keyword, options, page) => this.list(`/app/v1/search/index?keyword=${encodeURIComponent(keyword)}&source=0&page=${page}&size=24`, page)
    }

    comic = {
        loadInfo: async (id) => {
            if (!/^[a-zA-Z0-9_-]+$/.test(id)) throw "Invalid Zaimanhua comic ID"
            let data = await this.request(`/api/v1/comic2/comic/detail?comic_py=${encodeURIComponent(id)}`)
            let c = data.comicInfo
            if (!c || !c.title || !c.cover || !c.id || !Array.isArray(c.chapterList)) throw "Invalid Zaimanhua detail"
            if (c.canRead === false) throw "Zaimanhua comic is unavailable"
            let items = []
            for (let volume of c.chapterList) {
                if (!Array.isArray(volume.data)) throw "Invalid Zaimanhua volume"
                items.push(...volume.data)
            }
            items.sort((a, b) => Number(a.chapter_order || 0) - Number(b.chapter_order || 0))
            let chapters = new Map()
            let fees = {}
            for (let ch of items) {
                let ep = String(ch.chapter_id)
                if (!/^\d+$/.test(ep) || !ch.chapter_title || chapters.has(ep)) throw "Invalid Zaimanhua chapter"
                let paid = ch.is_fee === true || String(ch.is_fee) === "1"
                chapters.set(ep, ch.chapter_title + (paid ? " [付费]" : ""))
                fees[ep] = paid
            }
            if (!chapters.size) throw "Missing Zaimanhua chapters"
            this.saveData("comic_" + id, {id: c.id, fees: fees})
            let tags = {}
            for (let pair of [["作者", "authorsTagList"], ["类型", "themeTagList"], ["状态", "statusTagList"]]) {
                tags[pair[0]] = (c[pair[1]] || []).map(t => t.tagName)
            }
            return {title: c.title, cover: c.cover, description: c.description || "", tags: tags,
                chapters: chapters, chaptersComplete: true}
        },
        loadEp: async (id, ep) => {
            let cached = this.loadData("comic_" + id)
            if (!cached || !(ep in cached.fees)) {
                await this.comic.loadInfo(id)
                cached = this.loadData("comic_" + id)
            }
            if (!(ep in cached.fees)) throw "Unknown Zaimanhua chapter"
            if (cached.fees[ep]) throw "Zaimanhua chapter requires paid access"
            let data = await this.request(`/api/v1/comic2/chapter/detail?comic_id=${cached.id}&chapter_id=${encodeURIComponent(ep)}`)
            let c = data.chapterInfo
            if (!c || String(c.comic_id) !== String(cached.id) || String(c.chapter_id) !== String(ep)) throw "Zaimanhua chapter identity mismatch"
            if (!Array.isArray(c.page_url) || !c.page_url.length || c.page_url.some(u => typeof u !== "string" || !/^https?:\/\//.test(u))) throw "Missing Zaimanhua images"
            return {images: c.page_url}
        },
        onImageLoad: () => ({headers: {Referer: "https://v4api.zaimanhua.com/"}})
    }
}
