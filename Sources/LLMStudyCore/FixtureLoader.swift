import Foundation

enum FixtureLoader {
    struct CellBiologyTextFixture {
        let coursewareText: String
        let asrTexts: [String]
    }

    static func loadCellBiologyTextFixture() -> CellBiologyTextFixture {
        return CellBiologyTextFixture(
            coursewareText: embeddedCoursewareText,
            asrTexts: [embeddedASR1, embeddedASR2, embeddedASR3]
        )
    }

    private static let embeddedCoursewareText = """
    === Page 1 ===
    Chapter 18.
    Microtubules &
    Intermediate Filaments
    厦门大学生命科学学院
    主讲教师：靳全文
    School of Life Sciences
    Xiamen University

    === Page 2 ===
    Microtubules & Intermediate Filaments
    微管与中间丝/中间纤维
    MOLECULAR CELL BIOLOGY
    7th Edition (2013); 8th Edition (2016).
    Harvey Lodish et al.
    Chapter 18. Cell Organization and Movement II:
    Microtubules and Intermediate Filaments
    """

    private static let embeddedASR1 = """
    今天讲这章的内容，就是微管。前四个单元主要讲微管的结构、动态，以及结构和动态受什么调控。后面两个单元主要讲由微管组成的细胞器，比如纤毛、鞭毛和纺锤体。最后一个单元才是中间丝。不能简单按单元多少判断重要性，微管研究更丰富，所以教材里篇幅更大；中间丝不是不重要，而是相对研究没那么细。
    """

    private static let embeddedASR2 = """
    微管是三种细胞骨架里直径最粗的，大约 25nm，形成真正的管状结构。微丝和中间丝更像绳索状。光学显微镜下看到的通常不是单根微管，而是微管束。微管和微丝都有极性、动态性，并且都能附着马达蛋白；中间丝则不附着马达蛋白，这是非常不一样的地方。
    """

    private static let embeddedASR3 = """
    微管在体内分布很广，比如输卵管上皮细胞表面的纤毛、神经轴突内部。微管的基本结构是 13 根原纤丝围成一圈，形成管状结构。每根原纤丝由 alpha/beta 微管蛋白异二聚体重复组成。考试问基本单位时，答案通常是 alpha/beta 微管蛋白异二聚体，而不是单独的 alpha 或 beta。
    """
}
